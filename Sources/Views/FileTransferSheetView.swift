import Foundation
import PhotosUI
import PinnaceProtocol
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension Notification.Name {
  public static let veilOpenFileTransfer = Notification.Name("veil.openFileTransfer")
}

private struct PickedTransferMediaFile: Transferable, Sendable {
  let tempURL: URL
  let preferredName: String
  let contentType: UTType?

  static var transferRepresentation: some TransferRepresentation {
    FileRepresentation(importedContentType: .item) { received in
      let rawName = received.file.lastPathComponent.isEmpty
        ? "media-\(UUID().uuidString.prefix(8))"
        : received.file.lastPathComponent
      let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("veil-picker-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let dest = folder.appendingPathComponent(rawName)
      try FileManager.default.copyItem(at: received.file, to: dest)
      let type = UTType(filenameExtension: dest.pathExtension)
      return PickedTransferMediaFile(tempURL: dest, preferredName: rawName, contentType: type)
    }
  }
}

private struct QuickLookPreviewItem: Identifiable {
  let id = UUID()
  let url: URL
}

private struct QuickLookPreviewSheet: UIViewControllerRepresentable {
  let url: URL

  func makeCoordinator() -> Coordinator {
    Coordinator(url: url)
  }

  func makeUIViewController(context: Context) -> UINavigationController {
    let controller = QLPreviewController()
    controller.dataSource = context.coordinator
    return UINavigationController(rootViewController: controller)
  }

  func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {
    context.coordinator.url = url
    if let ql = uiViewController.viewControllers.first as? QLPreviewController {
      ql.reloadData()
    }
  }

  final class Coordinator: NSObject, QLPreviewControllerDataSource {
    var url: URL

    init(url: URL) {
      self.url = url
    }

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
      1
    }

    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
      url as NSURL
    }
  }
}

private struct FileSharePayload: Identifiable {
  let id = UUID()
  let url: URL
}

private struct FileShareActivitySheet: UIViewControllerRepresentable {
  let url: URL

  func makeUIViewController(context: Context) -> UIActivityViewController {
    let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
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

/// File staging & bidirectional chunked file transfer sheet (with automatic v0.1.4 fallback).
public struct FileTransferSheetView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.verticalSizeClass) private var verticalSizeClass

  public let session: PinnaceSessionClient
  @Bindable public var service: FileTransferService
  public let showsCloseButton: Bool

  @State private var showFileImporter: Bool = false
  @State private var selectedPhotoItems: [PhotosPickerItem] = []
  @State private var isFetchingMacClipboard: Bool = false
  @State private var activeOCRItemID: UUID? = nil
  @State private var activeClipboardImageItemID: UUID? = nil
  @State private var exportDocument: TextFileExportDocument? = nil
  @State private var exportDefaultFileName: String = "mac-clipboard.txt"
  @State private var showFileExporter: Bool = false
  @State private var exportBinaryDocument: BinaryFileExportDocument? = nil
  @State private var exportBinaryContentType: UTType = .data
  @State private var exportBinaryDefaultName: String = "file"
  @State private var showBinaryFileExporter: Bool = false
  @State private var quickLookItem: QuickLookPreviewItem? = nil
  @State private var shareFilePayload: FileSharePayload? = nil
  @State private var feedbackMessage: String? = nil
  @State private var feedbackIsError: Bool = false

  public init(
    session: PinnaceSessionClient,
    service: FileTransferService,
    showsCloseButton: Bool = true
  ) {
    self.session = session
    self.service = service
    self.showsCloseButton = showsCloseButton
  }

  private var isCompactLandscape: Bool {
    verticalSizeClass == .compact
  }

  private var hostDisplayName: String {
    session.activeTrustedHost?.displayName
      ?? session.hostInfo?.computerName
      ?? session.activeEndpoint?.host
      ?? "Mac"
  }

  private var effectiveCapability: FileTransferProtocolCapability {
    FileTransferProtocolCapability.resolved(
      supportsRichClipboard: session.supportsRichClipboard,
      supportsFileTransfer: session.supportsFileTransfer
    )
  }

  public var body: some View {
    VStack(spacing: 0) {
      if showsCloseButton {
        headerBar
      }

      ScrollView(showsIndicators: false) {
        VStack(alignment: .leading, spacing: 18) {
          protocolCapabilityCard
          quickActionsCard

          if session.supportsFileTransfer {
            hostFilesSection
          }

          if !service.transfers.isEmpty {
            transfersSection
          }

          stagedItemsSection

          if let feedbackMessage {
            feedbackBanner(text: feedbackMessage, isError: feedbackIsError)
              .transition(.opacity)
          }
        }
        .padding(.horizontal, 16)
        .padding(.top, showsCloseButton ? 8 : 14)
        .padding(.bottom, 28)
        .frame(maxWidth: isCompactLandscape ? 680 : .infinity)
        .frame(maxWidth: .infinity)
      }
    }
    .animation(VeilMotion.control, value: feedbackMessage)
    .animation(VeilMotion.control, value: service.stagedItems.count)
    .animation(VeilMotion.control, value: service.transfers.count)
    .animation(VeilMotion.control, value: service.hostFiles.count)
    .navigationTitle("文件与富媒体传输")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar(showsCloseButton ? .hidden : .visible, for: .navigationBar)
    .veilLiquidGlassSheetCanvas()
    .fileImporter(
      isPresented: $showFileImporter,
      allowedContentTypes: [.item],
      allowsMultipleSelection: true
    ) { result in
      handleImportedFiles(result)
    }
    .fileExporter(
      isPresented: $showFileExporter,
      document: exportDocument,
      contentType: .plainText,
      defaultFilename: exportDefaultFileName
    ) { result in
      switch result {
      case .success:
        setFeedback("已保存到 iPhone「文件」。", isError: false)
      case .failure(let error):
        if (error as? CocoaError)?.code != .userCancelled {
          setFeedback("导出文件失败，请重试。", isError: true)
        }
      }
    }
    .fileExporter(
      isPresented: $showBinaryFileExporter,
      document: exportBinaryDocument,
      contentType: exportBinaryContentType,
      defaultFilename: exportBinaryDefaultName
    ) { result in
      exportBinaryDocument = nil
      switch result {
      case .success:
        setFeedback("已保存到「文件」App。", isError: false)
      case .failure(let error):
        if (error as? CocoaError)?.code != .userCancelled {
          setFeedback("保存文件失败，请重试。", isError: true)
        }
      }
    }
    .sheet(item: $quickLookItem) { item in
      QuickLookPreviewSheet(url: item.url)
        .ignoresSafeArea()
    }
    .sheet(item: $shareFilePayload) { payload in
      FileShareActivitySheet(url: payload.url)
        .ignoresSafeArea()
    }
    .onChange(of: selectedPhotoItems) { _, newItems in
      guard !newItems.isEmpty else { return }
      Task { await importSelectedPhotos(newItems) }
    }
    .onAppear {
      if session.supportsFileTransfer && session.isActiveStreamingSession {
        session.fetchHostFiles()
      }
    }
  }

  // MARK: - Header

  private var headerBar: some View {
    SystemGlassContainer(spacing: 10) {
      ZStack {
        Text("文件与富媒体传输")
          .font(.system(size: 17, weight: .semibold))
          .foregroundStyle(.primary)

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
          .accessibilityLabel("关闭")
          .accessibilityIdentifier("fileTransferCloseButton")

          Spacer()

          if !service.stagedItems.isEmpty {
            Button("清空") {
              withAnimation(VeilMotion.control) {
                service.clearAll()
              }
              setFeedback("已清空本地暂存列表。", isError: false)
            }
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(VeilSurface.errorRed)
            .buttonStyle(.veilControl)
            .accessibilityIdentifier("fileTransferClearAllButton")
          }
        }
      }
    }
    .padding(.horizontal, 16)
    .padding(.top, isCompactLandscape ? 10 : 14)
    .padding(.bottom, isCompactLandscape ? 6 : 10)
  }

  // MARK: - Sections

  private var protocolCapabilityCard: some View {
    let cap = effectiveCapability
    return VStack(alignment: .leading, spacing: 6) {
      Text("传输通道状态（\(cap.protocolVersionLabel)）")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(spacing: 0) {
        capabilityRow(
          title: "文本文件与剪贴板（≤ 200 KB）",
          statusText: "双向可用",
          isSupported: true
        )
        Divider().padding(.leading, 16)
        capabilityRow(
          title: "双向图片剪贴板（≤ 8 MB）",
          statusText: cap.supportsImageClipboard ? "已就绪" : "需升级 Mac 端",
          isSupported: cap.supportsImageClipboard
        )
        Divider().padding(.leading, 16)
        capabilityRow(
          title: "双向分片文件传输（≤ 512 MB）",
          statusText: cap.supportsBinaryFileUpload ? "已就绪" : "需升级 Mac 端",
          isSupported: cap.supportsBinaryFileUpload
        )
      }
      .background(VeilSurface.sheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

      if !session.supportsFileTransfer {
        Text("需升级 Mac 端 Veil/PinnaceHost 以开启双向文件与图片传输，纯文本与 OCR 仍可正常使用。")
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
          .padding(.horizontal, 6)
      }
    }
  }

  private func capabilityRow(title: String, statusText: String, isSupported: Bool) -> some View {
    HStack(spacing: 10) {
      Text(title)
        .font(.system(size: 14.5))
        .foregroundStyle(.primary)
      Spacer()
      Text(statusText)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(isSupported ? VeilSurface.onlineGreen : .secondary)
    }
    .padding(.horizontal, 16)
    .frame(minHeight: 44)
  }

  private var quickActionsCard: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(session.supportsFileTransfer ? "发送文件或媒体到 Mac" : "添加或拉取")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(spacing: 0) {
        Button {
          showFileImporter = true
        } label: {
          HStack(spacing: 10) {
            Label(
              session.supportsFileTransfer ? "选择文件发送到 Mac" : "选择本地文件",
              systemImage: "folder.badge.plus"
            )
            .font(.system(size: 15.5))
            .foregroundStyle(.primary)
            Spacer()
            Image(systemName: "chevron.right")
              .font(.system(size: 12.5, weight: .semibold))
              .foregroundStyle(.tertiary)
          }
          .padding(.horizontal, 16)
          .frame(minHeight: 48)
        }
        .buttonStyle(.veilRow)
        .accessibilityIdentifier("fileTransferPickFileButton")

        Divider().padding(.leading, 16)

        let supportsFileTransfer = session.supportsFileTransfer
        PhotosPicker(
          selection: $selectedPhotoItems,
          maxSelectionCount: 5,
          matching: supportsFileTransfer ? .any(of: [.images, .videos]) : .images
        ) {
          HStack(spacing: 10) {
            Label(
              supportsFileTransfer ? "选择相册图片/视频发送到 Mac" : "选择相册图片",
              systemImage: "photo.on.rectangle.angled"
            )
            .font(.system(size: 15.5))
            .foregroundStyle(.primary)
            Spacer()
            Image(systemName: "chevron.right")
              .font(.system(size: 12.5, weight: .semibold))
              .foregroundStyle(.tertiary)
          }
          .padding(.horizontal, 16)
          .frame(minHeight: 48)
        }
        .accessibilityIdentifier("fileTransferPickPhotoButton")

        Divider().padding(.leading, 16)

        Button {
          Task { await fetchMacClipboardIntoStagedFile() }
        } label: {
          HStack(spacing: 10) {
            Label("拉取 Mac 剪贴板存为文件", systemImage: "square.and.arrow.down.on.square")
              .font(.system(size: 15.5))
              .foregroundStyle(.primary)
            Spacer()
            if isFetchingMacClipboard {
              ProgressView()
                .controlSize(.small)
            }
          }
          .padding(.horizontal, 16)
          .frame(minHeight: 48)
        }
        .buttonStyle(.veilRow)
        .disabled(isFetchingMacClipboard || !session.isActiveStreamingSession)
        .accessibilityIdentifier("fileTransferFetchMacClipboardButton")
      }
      .background(VeilSurface.sheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
  }

  private var hostFilesSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text("Mac 可下载文件（\(service.hostFiles.count)）")
          .font(.system(size: 13))
          .foregroundStyle(.secondary)
        Spacer()
        Button {
          session.fetchHostFiles()
        } label: {
          HStack(spacing: 4) {
            if service.isRefreshingHostFiles {
              ProgressView()
                .controlSize(.mini)
            } else {
              Image(systemName: "arrow.clockwise")
                .font(.system(size: 12, weight: .semibold))
            }
            Text("刷新")
              .font(.system(size: 12.5, weight: .medium))
          }
          .foregroundStyle(Color.accentColor)
        }
        .buttonStyle(.veilControl)
        .disabled(service.isRefreshingHostFiles || !session.isActiveStreamingSession)
        .accessibilityIdentifier("fileTransferRefreshHostFilesButton")
      }
      .padding(.horizontal, 6)

      if service.hostFiles.isEmpty {
        VStack(spacing: 6) {
          Image(systemName: "macbook.and.iphone")
            .font(.system(size: 22))
            .foregroundStyle(.secondary)
          Text("Mac 暂无共享文件")
            .font(.system(size: 14.5, weight: .medium))
            .foregroundStyle(.primary)
          Text("在 Mac 访达中复制 (⌘C) 或选中任意文件后点击「刷新」，即可直接下载到 iPhone/iPad。")
            .font(.system(size: 12.5))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .padding(.horizontal, 16)
        .background(VeilSurface.sheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
      } else {
        VStack(spacing: 0) {
          ForEach(Array(service.hostFiles.enumerated()), id: \.element.id) { index, file in
            if index > 0 {
              Divider().padding(.leading, 16)
            }
            hostFileRow(file)
          }
        }
        .background(VeilSurface.sheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
      }
    }
  }

  private func hostFileRow(_ file: FileTransferInfo) -> some View {
    let matchingRecord = service.transfers.first(where: { $0.id == file.id })
    let isDownloading = matchingRecord?.phase.isActive == true

    return Button {
      startHostFileDownload(file)
    } label: {
      HStack(spacing: 12) {
        Image(systemName: "doc.fill")
          .font(.system(size: 18))
          .foregroundStyle(Color.accentColor)
          .frame(width: 34, height: 34)
          .background(VeilSurface.sheetSubcardBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

        VStack(alignment: .leading, spacing: 2) {
          Text(file.name)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .truncationMode(.middle)

          Text(FileTransferService.formatByteCount(file.size))
            .font(.system(size: 12.5))
            .foregroundStyle(.secondary)
        }

        Spacer(minLength: 8)

        if isDownloading {
          ProgressView()
            .controlSize(.small)
        } else {
          Label("下载", systemImage: "arrow.down.circle.fill")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color.accentColor)
        }
      }
      .padding(.horizontal, 16)
      .frame(minHeight: 54)
    }
    .buttonStyle(.veilRow)
    .disabled(isDownloading || !session.isActiveStreamingSession)
    .accessibilityIdentifier("hostFileDownloadRow_\(file.id)")
  }

  private var transfersSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text("传输任务（\(service.transfers.count)）")
          .font(.system(size: 13))
          .foregroundStyle(.secondary)
        Spacer()
        if service.transfers.contains(where: { !$0.phase.isActive }) {
          Button("清除已完成") {
            withAnimation(VeilMotion.control) {
              service.clearCompletedTransfers()
            }
          }
          .font(.system(size: 12.5, weight: .medium))
          .foregroundStyle(.secondary)
          .buttonStyle(.veilControl)
        }
      }
      .padding(.horizontal, 6)

      VStack(spacing: 10) {
        ForEach(service.transfers) { record in
          transferRecordCard(record)
        }
      }
    }
  }

  private func transferRecordCard(_ record: FileTransferRecord) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 10) {
        Image(systemName: record.direction == .upload ? "arrow.up.doc.fill" : "arrow.down.doc.fill")
          .font(.system(size: 18))
          .foregroundStyle(transferAccentColor(for: record.phase))
          .frame(width: 36, height: 36)
          .background(VeilSurface.sheetSubcardBackground, in: RoundedRectangle(cornerRadius: 9, style: .continuous))

        VStack(alignment: .leading, spacing: 2) {
          Text(record.fileName)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .truncationMode(.middle)

          Text("\(record.direction.label) · \(record.formattedSize)")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)

          Text(record.statusText)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(transferAccentColor(for: record.phase))
            .lineLimit(2)
        }

        Spacer(minLength: 6)

        if record.phase.isActive {
          Button("取消") {
            service.cancelTransfer(id: record.id, session: session)
          }
          .font(.system(size: 12.5, weight: .semibold))
          .foregroundStyle(VeilSurface.errorRed)
          .padding(.horizontal, 10)
          .frame(height: 28)
          .background(VeilSurface.sheetSubcardBackground, in: Capsule())
          .buttonStyle(.veilControl)
          .accessibilityIdentifier("cancelTransferButton_\(record.id)")
        } else {
          Button {
            withAnimation(VeilMotion.control) {
              service.removeTransfer(id: record.id)
            }
          } label: {
            Image(systemName: "xmark")
              .font(.system(size: 12, weight: .semibold))
              .foregroundStyle(.secondary)
              .frame(width: 28, height: 28)
          }
          .buttonStyle(.veilCompactIcon)
          .accessibilityLabel("移除记录")
        }
      }

      if record.phase.isActive {
        ProgressView(value: record.progress)
          .progressViewStyle(.linear)
      }

      if case .completed(_, let localURL, _) = record.phase,
         record.direction == .download,
         let localURL
      {
        HStack(spacing: 8) {
          Button {
            quickLookItem = QuickLookPreviewItem(url: localURL)
          } label: {
            Label("预览", systemImage: "eye")
              .font(.system(size: 13, weight: .semibold))
              .foregroundStyle(.white)
              .padding(.horizontal, 12)
              .frame(height: 34)
              .background(Color.accentColor, in: Capsule())
          }
          .buttonStyle(.veilControl)
          .accessibilityIdentifier("previewDownloadButton_\(record.id)")

          Button {
            let ext = localURL.pathExtension
            exportBinaryContentType = (record.mimeType.flatMap { UTType(mimeType: $0) })
              ?? UTType(filenameExtension: ext)
              ?? .data
            exportBinaryDefaultName = record.fileName
            exportBinaryDocument = BinaryFileExportDocument(fileURL: localURL)
            showBinaryFileExporter = true
          } label: {
            Label("存到文件 App", systemImage: "square.and.arrow.down")
              .font(.system(size: 13, weight: .medium))
              .foregroundStyle(.primary)
              .padding(.horizontal, 12)
              .frame(height: 34)
              .background(VeilSurface.sheetSubcardBackground, in: Capsule())
          }
          .buttonStyle(.veilControl)
          .accessibilityIdentifier("exportDownloadToFilesButton_\(record.id)")

          Button {
            shareFilePayload = FileSharePayload(url: localURL)
          } label: {
            Label("分享", systemImage: "square.and.arrow.up")
              .font(.system(size: 13, weight: .medium))
              .foregroundStyle(.primary)
              .padding(.horizontal, 12)
              .frame(height: 34)
              .background(VeilSurface.sheetSubcardBackground, in: Capsule())
          }
          .buttonStyle(.veilControl)
        }
      }
    }
    .padding(14)
    .background(VeilSurface.sheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
  }

  private func transferAccentColor(for phase: FileTransferPhase) -> Color {
    switch phase {
    case .completed:
      return VeilSurface.onlineGreen
    case .failed:
      return VeilSurface.errorRed
    case .cancelled:
      return .secondary
    case .preparing, .awaitingAck, .transferring, .verifying:
      return Color.accentColor
    }
  }

  private var stagedItemsSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("已暂存项目（\(service.stagedItems.count)）")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      if service.stagedItems.isEmpty {
        VStack(spacing: 8) {
          Image(systemName: "tray")
            .font(.system(size: 26))
            .foregroundStyle(.secondary)
          Text("暂无已暂存文件或图片")
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(.primary)
          Text(
            session.supportsFileTransfer
              ? "可从「文件」或「相册」选取任意文件/照片/视频直传至 Mac ~/Downloads/Veil/，或从上方列表下载 Mac 文件。"
              : "可从「文件」或「相册」导入文本/图片发送到 Mac，或将 Mac 剪贴板保存为文件导出。"
          )
          .font(.system(size: 13))
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .padding(.horizontal, 16)
        .background(VeilSurface.sheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
      } else {
        VStack(spacing: 12) {
          ForEach(service.stagedItems) { item in
            stagedItemCard(item)
          }
        }
      }
    }
  }

  private func stagedItemCard(_ item: StagedTransferItem) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 12) {
        stagedItemThumbnail(item)

        VStack(alignment: .leading, spacing: 3) {
          Text(item.fileName)
            .font(.system(size: 15.5, weight: .semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .truncationMode(.middle)

          Text("\(item.kindLabel) · \(item.formattedSize)")
            .font(.system(size: 12.5))
            .foregroundStyle(.secondary)

          if let summary = item.lastActionSummary, !summary.isEmpty {
            Text(summary)
              .font(.system(size: 12, weight: .medium))
              .foregroundStyle(VeilSurface.onlineGreen)
          }
        }

        Spacer(minLength: 4)

        Button(role: .destructive) {
          withAnimation(VeilMotion.control) {
            service.removeItem(id: item.id)
          }
        } label: {
          Image(systemName: "trash")
            .font(.system(size: 14))
            .foregroundStyle(.secondary)
            .frame(width: 30, height: 30)
        }
        .buttonStyle(.veilCompactIcon)
        .accessibilityLabel("移除")
      }

      switch item.kind {
      case .textFile(let text):
        HStack(spacing: 8) {
          if session.supportsFileTransfer {
            Button {
              startUploadForStagedItem(item)
            } label: {
              Label("发送到 Mac", systemImage: "arrow.up.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(Color.accentColor, in: Capsule())
            }
            .buttonStyle(.veilControl)
            .disabled(!session.isActiveStreamingSession)
          }

          Button {
            sendTextToMacClipboard(item)
          } label: {
            Label("写入 Mac 剪贴板", systemImage: "doc.on.clipboard")
              .font(.system(size: 13, weight: .semibold))
              .foregroundStyle(session.supportsFileTransfer ? Color.primary : .white)
              .padding(.horizontal, 12)
              .frame(height: 34)
              .background(
                session.supportsFileTransfer ? VeilSurface.sheetSubcardBackground : Color.accentColor,
                in: Capsule()
              )
          }
          .buttonStyle(.veilControl)
          .disabled(!item.canSendTextToMac || !session.isActiveStreamingSession)
        }

        HStack(spacing: 8) {
          Button {
            injectTextToMac(item)
          } label: {
            Label("注入输入框", systemImage: "arrow.up.doc")
              .font(.system(size: 13, weight: .medium))
              .foregroundStyle(.primary)
              .padding(.horizontal, 12)
              .frame(height: 34)
              .background(VeilSurface.sheetSubcardBackground, in: Capsule())
          }
          .buttonStyle(.veilControl)
          .disabled(!item.canSendTextToMac || !session.isActiveStreamingSession)

          Button {
            exportDocument = TextFileExportDocument(text: text)
            exportDefaultFileName = item.fileName
            showFileExporter = true
          } label: {
            Label("存到「文件」", systemImage: "square.and.arrow.down")
              .font(.system(size: 13, weight: .medium))
              .foregroundStyle(.primary)
              .padding(.horizontal, 12)
              .frame(height: 34)
              .background(VeilSurface.sheetSubcardBackground, in: Capsule())
          }
          .buttonStyle(.veilControl)

          ShareLink(item: item.localURL) {
            Label("分享", systemImage: "square.and.arrow.up")
              .font(.system(size: 13, weight: .medium))
              .foregroundStyle(.primary)
              .padding(.horizontal, 12)
              .frame(height: 34)
              .background(VeilSurface.sheetSubcardBackground, in: Capsule())
          }
        }

      case .image:
        HStack(spacing: 8) {
          if session.supportsFileTransfer {
            Button {
              startUploadForStagedItem(item)
            } label: {
              Label("发送到 Mac", systemImage: "arrow.up.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(Color.accentColor, in: Capsule())
            }
            .buttonStyle(.veilControl)
            .disabled(!session.isActiveStreamingSession)
          }

          if session.supportsRichClipboard {
            Button {
              Task { await sendStagedImageToMacClipboard(item) }
            } label: {
              HStack(spacing: 6) {
                if activeClipboardImageItemID == item.id {
                  ProgressView()
                    .controlSize(.mini)
                    .tint(session.supportsFileTransfer ? Color.primary : .white)
                } else {
                  Image(systemName: "photo.badge.arrow.down")
                    .font(.system(size: 13, weight: .semibold))
                }
                Text("写入 Mac 剪贴板")
                  .font(.system(size: 13, weight: .semibold))
              }
              .foregroundStyle(session.supportsFileTransfer ? Color.primary : .white)
              .padding(.horizontal, 12)
              .frame(height: 34)
              .background(
                session.supportsFileTransfer ? VeilSurface.sheetSubcardBackground : Color.accentColor,
                in: Capsule()
              )
            }
            .buttonStyle(.veilControl)
            .disabled(activeClipboardImageItemID == item.id || !session.isActiveStreamingSession)
          }
        }

        HStack(spacing: 8) {
          Button {
            Task { await recognizeImageTextToMac(item) }
          } label: {
            HStack(spacing: 6) {
              if activeOCRItemID == item.id {
                ProgressView()
                  .controlSize(.mini)
                  .tint((!session.supportsFileTransfer && !session.supportsRichClipboard) ? .white : Color.primary)
              } else {
                Image(systemName: "text.viewfinder")
                  .font(.system(size: 13, weight: .semibold))
              }
              Text("识别文字传 Mac")
                .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle((!session.supportsFileTransfer && !session.supportsRichClipboard) ? .white : Color.primary)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(
              (!session.supportsFileTransfer && !session.supportsRichClipboard)
                ? Color.accentColor
                : VeilSurface.sheetSubcardBackground,
              in: Capsule()
            )
          }
          .buttonStyle(.veilControl)
          .disabled(activeOCRItemID == item.id || !session.isActiveStreamingSession)

          Button {
            service.copyItemToLocalPasteboard(item)
            HapticFeedback.shared.impact(.light)
            setFeedback("已将图片复制到 iPhone 剪贴板。", isError: false)
          } label: {
            Label("复制图片", systemImage: "doc.on.doc")
              .font(.system(size: 13, weight: .medium))
              .foregroundStyle(.primary)
              .padding(.horizontal, 12)
              .frame(height: 34)
              .background(VeilSurface.sheetSubcardBackground, in: Capsule())
          }
          .buttonStyle(.veilControl)

          ShareLink(item: item.localURL) {
            Label("分享", systemImage: "square.and.arrow.up")
              .font(.system(size: 13, weight: .medium))
              .foregroundStyle(.primary)
              .padding(.horizontal, 12)
              .frame(height: 34)
              .background(VeilSurface.sheetSubcardBackground, in: Capsule())
          }
        }

        if !session.supportsRichClipboard && !session.supportsFileTransfer {
          Text("需升级 Mac 端 Veil/PinnaceHost 以开启原图与文件直传，当前支持本地识别图中文字写入 Mac。")
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
        }

      case .binaryFile:
        HStack(spacing: 8) {
          if session.supportsFileTransfer {
            Button {
              startUploadForStagedItem(item)
            } label: {
              Label("发送到 Mac", systemImage: "arrow.up.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(Color.accentColor, in: Capsule())
            }
            .buttonStyle(.veilControl)
            .disabled(!session.isActiveStreamingSession)
          }

          ShareLink(item: item.localURL) {
            Label("分享 / 导出", systemImage: "square.and.arrow.up")
              .font(.system(size: 13, weight: .medium))
              .foregroundStyle(.primary)
              .padding(.horizontal, 12)
              .frame(height: 34)
              .background(VeilSurface.sheetSubcardBackground, in: Capsule())
          }
        }

        if !session.supportsFileTransfer {
          Text("需升级 Mac 端 Veil/PinnaceHost 以开启双向文件传输。")
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
        }
      }
    }
    .padding(14)
    .background(VeilSurface.sheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
  }

  @ViewBuilder
  private func stagedItemThumbnail(_ item: StagedTransferItem) -> some View {
    if case .image = item.kind,
       let data = try? Data(contentsOf: item.localURL),
       let img = UIImage(data: data)
    {
      Image(uiImage: img)
        .resizable()
        .scaledToFill()
        .frame(width: 44, height: 44)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    } else {
      Image(systemName: item.systemImageName)
        .font(.system(size: 20, weight: .medium))
        .foregroundStyle(Color.accentColor)
        .frame(width: 44, height: 44)
        .background(VeilSurface.sheetSubcardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
  }

  private func feedbackBanner(text: String, isError: Bool) -> some View {
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
        .font(.system(size: 14))
        .foregroundStyle(isError ? VeilSurface.errorRed : VeilSurface.onlineGreen)
        .padding(.top, 2)
      Text(text)
        .font(.system(size: 13.5))
        .foregroundStyle(.primary)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
    }
    .padding(14)
    .background(VeilSurface.sheetCardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
  }

  // MARK: - Actions

  private func handleImportedFiles(_ result: Result<[URL], Error>) {
    switch result {
    case .success(let urls):
      var addedCount = 0
      var startedUploads = 0
      for url in urls {
        do {
          let item = try service.stageImportedFile(from: url)
          addedCount += 1
          if session.supportsFileTransfer && session.isActiveStreamingSession {
            _ = try service.startUpload(for: item, session: session)
            startedUploads += 1
          }
        } catch {
          setFeedback(error.localizedDescription, isError: true)
        }
      }
      if startedUploads > 0 {
        HapticFeedback.shared.impact(.light)
        setFeedback("已开始发送 \(startedUploads) 个文件至 Mac ~/Downloads/Veil/。", isError: false)
      } else if addedCount > 0 {
        HapticFeedback.shared.impact(.light)
        setFeedback("已导入 \(addedCount) 个文件。", isError: false)
      }
    case .failure:
      setFeedback("未能导入所选文件，请重试。", isError: true)
    }
  }

  private func importSelectedPhotos(_ items: [PhotosPickerItem]) async {
    defer { selectedPhotoItems = [] }
    var addedCount = 0
    var startedUploads = 0
    var lastError: String?

    for item in items {
      do {
        if let picked = try await item.loadTransferable(type: PickedTransferMediaFile.self) {
          defer {
            try? FileManager.default.removeItem(at: picked.tempURL.deletingLastPathComponent())
          }
          let staged = try service.stageCopiedMediaFile(
            from: picked.tempURL,
            preferredName: picked.preferredName,
            contentType: picked.contentType
          )
          addedCount += 1
          if session.supportsFileTransfer && session.isActiveStreamingSession {
            _ = try service.startUpload(for: staged, session: session)
            startedUploads += 1
          }
        } else if let data = try? await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data)
        {
          let staged = try service.stageImage(image)
          addedCount += 1
          if session.supportsFileTransfer && session.isActiveStreamingSession {
            _ = try service.startUpload(for: staged, session: session)
            startedUploads += 1
          }
        }
      } catch {
        lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
      }
    }

    if startedUploads > 0 {
      HapticFeedback.shared.impact(.light)
      setFeedback("已开始发送 \(startedUploads) 项媒体至 Mac ~/Downloads/Veil/。", isError: false)
    } else if addedCount > 0 {
      HapticFeedback.shared.impact(.light)
      setFeedback("已添加 \(addedCount) 项相册媒体。", isError: false)
    } else {
      setFeedback(lastError ?? "未能读取所选相册项目。", isError: true)
    }
  }

  private func startUploadForStagedItem(_ item: StagedTransferItem) {
    do {
      _ = try service.startUpload(for: item, session: session)
      HapticFeedback.shared.impact(.light)
      setFeedback("已开始发送「\(item.fileName)」至 Mac ~/Downloads/Veil/。", isError: false)
    } catch {
      setFeedback(error.localizedDescription, isError: true)
    }
  }

  private func startHostFileDownload(_ file: FileTransferInfo) {
    do {
      try service.requestHostFileDownload(file, session: session)
      HapticFeedback.shared.impact(.light)
      setFeedback("正在从 Mac 下载「\(file.name)」…", isError: false)
    } catch {
      setFeedback(error.localizedDescription, isError: true)
    }
  }

  private func fetchMacClipboardIntoStagedFile() async {
    guard !isFetchingMacClipboard else { return }
    isFetchingMacClipboard = true
    defer { isFetchingMacClipboard = false }

    switch await session.fetchClipboardResult() {
    case .received(let text):
      guard let text, !text.isEmpty else {
        setFeedback("Mac 剪贴板为空，无法创建文件。", isError: false)
        return
      }
      do {
        let item = try service.stageMacClipboardText(text, hostName: hostDisplayName)
        HapticFeedback.shared.impact(.light)
        setFeedback("已保存为「\(item.fileName)」。", isError: false)
      } catch {
        setFeedback(error.localizedDescription, isError: true)
      }
    case .timedOut:
      setFeedback("读取 Mac 剪贴板超时，请重试。", isError: true)
    case .unavailable:
      setFeedback("当前未连接到 Mac。", isError: true)
    }
  }

  private func sendTextToMacClipboard(_ item: StagedTransferItem) {
    do {
      try service.sendTextItemToMacClipboard(item, session: session)
      HapticFeedback.shared.impact(.light)
      setFeedback("已将「\(item.fileName)」文本写入 Mac 剪贴板。", isError: false)
    } catch {
      setFeedback(error.localizedDescription, isError: true)
    }
  }

  private func injectTextToMac(_ item: StagedTransferItem) {
    do {
      try service.injectTextItemToMac(item, session: session)
      HapticFeedback.shared.impact(.light)
      setFeedback("已将「\(item.fileName)」注入 Mac 当前焦点输入框。", isError: false)
    } catch {
      setFeedback(error.localizedDescription, isError: true)
    }
  }

  private func sendStagedImageToMacClipboard(_ item: StagedTransferItem) async {
    guard activeClipboardImageItemID == nil else { return }
    guard session.isActiveStreamingSession else {
      setFeedback("当前未连接到 Mac。", isError: true)
      return
    }
    guard let data = try? Data(contentsOf: item.localURL),
          let image = UIImage(data: data)
    else {
      setFeedback("无法读取该图片。", isError: true)
      return
    }
    activeClipboardImageItemID = item.id
    defer { activeClipboardImageItemID = nil }

    switch await session.setClipboardImage(image, originalData: data) {
    case .success:
      service.updateSummary(id: item.id, summary: "已写入 Mac 图片剪贴板")
      HapticFeedback.shared.impact(.light)
      setFeedback("已将「\(item.fileName)」写入 Mac 剪贴板。", isError: false)
    case .failure(let error):
      setFeedback((error as? LocalizedError)?.errorDescription ?? error.localizedDescription, isError: true)
    }
  }

  private func recognizeImageTextToMac(_ item: StagedTransferItem) async {
    guard activeOCRItemID == nil else { return }
    guard session.isActiveStreamingSession else {
      setFeedback("当前未连接到 Mac。", isError: true)
      return
    }
    guard let data = try? Data(contentsOf: item.localURL),
          let image = UIImage(data: data)
    else {
      setFeedback("无法读取该图片。", isError: true)
      return
    }
    activeOCRItemID = item.id
    defer { activeOCRItemID = nil }
    do {
      let result = try await service.recognizeText(in: image)
      let bytes = result.fullText.utf8.count
      guard bytes <= effectiveCapability.maxTextClipboardBytes else {
        setFeedback("识别出的文字超过 256 KB 上限，已跳过发送。", isError: true)
        return
      }
      session.setClipboard(text: result.fullText)
      service.updateSummary(id: item.id, summary: "已提取 \(result.fullText.count) 字写入 Mac")
      HapticFeedback.shared.impact(.light)
      setFeedback("已识别图片中的 \(result.fullText.count) 字并写入 Mac 剪贴板。", isError: false)
    } catch {
      setFeedback(error.localizedDescription, isError: true)
    }
  }

  private func setFeedback(_ message: String, isError: Bool) {
    feedbackIsError = isError
    feedbackMessage = message
  }
}
