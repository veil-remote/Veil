import CoreVideo
import PhotosUI
import PinnaceProtocol
import SwiftUI
import UIKit
import UniformTypeIdentifiers

private struct ClipboardImageExportDocument: FileDocument, Sendable {
  static let readableContentTypes: [UTType] = [.png, .jpeg, .image]

  let data: Data

  init(data: Data) {
    self.data = data
  }

  init(configuration: ReadConfiguration) throws {
    throw CocoaError(.featureUnsupported)
  }

  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: data)
  }
}

private struct ClipboardImageSharePayload: Identifiable {
  let id = UUID()
  let image: UIImage
}

private struct ClipboardImageShareSheet: UIViewControllerRepresentable {
  let image: UIImage

  func makeUIViewController(context: Context) -> UIActivityViewController {
    let controller = UIActivityViewController(activityItems: [image], applicationActivities: nil)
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

public struct ClipboardSheetView: View {
  @Environment(\.dismiss) private var dismiss
  @Namespace private var screenTextZoomNamespace

  public let session: PinnaceSessionClient
  public let captureScreenPixelBuffer: (@MainActor () -> CVPixelBuffer?)?
  public let fileTransferService: FileTransferService?
  public let onOpenFileTransfer: (() -> Void)?
  public let onOpenMacAuthApproval: (() -> Void)?

  @State private var localClipboardText: String = UIPasteboard.general.string ?? ""
  @State private var richSnapshot: RichLocalPasteboardSnapshot = FileTransferService.captureLocalPasteboardSnapshot()
  @State private var selectedPhotoItem: PhotosPickerItem? = nil
  @State private var selectedPhotoForOCRItem: PhotosPickerItem? = nil
  @State private var isProcessingRichMedia = false
  @State private var showImportTextFilePicker = false
  @State private var showExportRemoteTextSheet = false
  @State private var exportRemoteDocument: TextFileExportDocument? = nil
  @State private var showExportRemoteImageSheet = false
  @State private var exportRemoteImageDocument: ClipboardImageExportDocument? = nil
  @State private var exportRemoteImageType: UTType = .png
  @State private var exportRemoteImageFilename: String = "Mac剪贴板图片.png"
  @State private var shareImagePayload: ClipboardImageSharePayload? = nil
  @State private var fallbackTransferService = FileTransferService()
  @State private var feedbackMessage: String?
  @State private var isFetchingRemoteClipboard = false
  @State private var isFetchingRemoteClipboardImage = false
  @State private var isRecognizingScreenText = false
  @State private var screenTextFeedbackMessage: String?
  @State private var recognizedScreenText: ScreenTextRecognitionResult?
  @State private var isSendingSelectAllCopy = false

  public init(
    session: PinnaceSessionClient,
    captureScreenPixelBuffer: (@MainActor () -> CVPixelBuffer?)? = nil,
    fileTransferService: FileTransferService? = nil,
    onOpenFileTransfer: (() -> Void)? = nil,
    onOpenMacAuthApproval: (() -> Void)? = nil
  ) {
    self.session = session
    self.captureScreenPixelBuffer = captureScreenPixelBuffer
    self.fileTransferService = fileTransferService
    self.onOpenFileTransfer = onOpenFileTransfer
    self.onOpenMacAuthApproval = onOpenMacAuthApproval
  }

  private var resolvedTransferService: FileTransferService {
    fileTransferService ?? fallbackTransferService
  }

  private var hasLocalText: Bool {
    !localClipboardText.isEmpty
  }

  private var remoteClipboardPreviewText: String? {
    guard let text = session.remoteClipboardText, !text.isEmpty else { return nil }
    return text
  }

  private var clipboardImageAutoSyncBinding: Binding<Bool> {
    Binding(
      get: { session.isClipboardImageAutoSyncEnabled },
      set: { session.setClipboardImageAutoSyncEnabled($0) }
    )
  }

  public var body: some View {
    NavigationStack {
      Form {
        Section {
          Button {
            recognizeScreenText()
          } label: {
            HStack {
              Label("识别屏幕文字", systemImage: "text.viewfinder")
              if isRecognizingScreenText {
                Spacer()
                ProgressView()
              }
            }
          }
          .disabled(isRecognizingScreenText)
          .matchedTransitionSource(id: "recognizeScreenText", in: screenTextZoomNamespace)
          .accessibilityIdentifier("recognizeScreenTextButton")
        } header: {
          Text("屏幕文字")
        } footer: {
          if let screenTextFeedbackMessage {
            Text(screenTextFeedbackMessage)
              .font(.footnote)
              .foregroundStyle(.secondary)
          }
        }

        Section("iPhone 当前剪贴板") {
          TextEditor(text: $localClipboardText)
            .frame(minHeight: 72)
            .font(.body)

          Button {
            session.clipboardMonitor.noteSentText(localClipboardText)
            UIPasteboard.general.string = localClipboardText
            session.sendText(localClipboardText)
            feedbackMessage = "已发送到 Mac 当前焦点输入框。"
          } label: {
            Label("直接文本注入到 Mac", systemImage: "arrow.up.doc")
          }
          .disabled(localClipboardText.trimmingCharacters(in: .newlines).isEmpty)

          Button {
            let byteCount = localClipboardText.utf8.count
            guard byteCount <= ClipboardSyncMonitor.maxClipboardUTF8Bytes else {
              feedbackMessage = "剪贴板文本超过 256 KB 上限，未写入 Mac。"
              return
            }
            session.setClipboard(text: localClipboardText)
            feedbackMessage = "已写入 Mac 剪贴板。"
          } label: {
            Label("写入 Mac 剪贴板", systemImage: "square.and.arrow.up")
          }
          .disabled(!hasLocalText)

          Button {
            localClipboardText = UIPasteboard.general.string ?? ""
            richSnapshot = FileTransferService.captureLocalPasteboardSnapshot()
            feedbackMessage = "已刷新本地剪贴板内容。"
          } label: {
            Label("重新读取 iPhone 剪贴板", systemImage: "arrow.clockwise")
          }

          if let pasteboardImage = richSnapshot.image {
            HStack(spacing: 12) {
              Image(uiImage: pasteboardImage)
                .resizable()
                .scaledToFill()
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

              VStack(alignment: .leading, spacing: 2) {
                Text("检测到 iPhone 剪贴板图片")
                  .font(.subheadline.weight(.medium))
                if let size = richSnapshot.imagePixelSize {
                  let suffix = session.supportsRichClipboard
                    ? "支持原图写入 Mac"
                    : "需升级 Mac 端以支持原图直传"
                  Text("\(Int(size.width)) × \(Int(size.height)) · \(suffix)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
              }
            }

            if session.supportsRichClipboard {
              Button {
                Task { await sendImageDirectToMac(pasteboardImage, originalData: nil) }
              } label: {
                HStack {
                  Label("写入图片到 Mac 剪贴板", systemImage: "photo.badge.arrow.down")
                  if isProcessingRichMedia {
                    Spacer()
                    ProgressView()
                  }
                }
              }
              .disabled(isProcessingRichMedia || !session.isActiveStreamingSession)
              .accessibilityIdentifier("sendClipboardImageToMacButton")
            }

            Button {
              Task { await recognizeAndSendImageToMac(pasteboardImage, stageCopy: false) }
            } label: {
              HStack {
                Label("识别图片文字写入 Mac", systemImage: "text.viewfinder")
                if isProcessingRichMedia {
                  Spacer()
                  ProgressView()
                }
              }
            }
            .disabled(isProcessingRichMedia || !session.isActiveStreamingSession)
          }

          if let url = richSnapshot.url, url.absoluteString != localClipboardText {
            Button {
              session.setClipboard(text: url.absoluteString)
              localClipboardText = url.absoluteString
              feedbackMessage = "已将剪贴板链接写入 Mac 剪贴板。"
            } label: {
              Label("写入剪贴板链接到 Mac", systemImage: "link")
            }
            .disabled(!session.isActiveStreamingSession)
          }

          if session.supportsRichClipboard {
            PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
              Label("从相册选图写入 Mac 剪贴板", systemImage: "photo.on.rectangle")
            }
            .disabled(isProcessingRichMedia || !session.isActiveStreamingSession)
            .accessibilityIdentifier("pickPhotoSendToMacClipboardButton")

            PhotosPicker(selection: $selectedPhotoForOCRItem, matching: .images) {
              Label("从相册选图识别文字 (OCR)", systemImage: "text.viewfinder")
            }
            .disabled(isProcessingRichMedia || !session.isActiveStreamingSession)
          } else {
            PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
              Label("从相册选图识别文字写入 Mac", systemImage: "photo.on.rectangle")
            }
            .disabled(isProcessingRichMedia || !session.isActiveStreamingSession)
          }

          Button {
            showImportTextFilePicker = true
          } label: {
            Label("从文件导入文本到 Mac", systemImage: "doc.badge.arrow.up")
          }
          .disabled(!session.isActiveStreamingSession)
        }

        Section {
          if let remoteText = remoteClipboardPreviewText {
            Text(remoteText)
              .font(.body)
              .foregroundStyle(.primary)
              .textSelection(.enabled)
              .lineLimit(6)
              .frame(maxWidth: .infinity, alignment: .leading)
          } else {
            Text("Mac 剪贴板暂无文本")
              .font(.body)
              .foregroundStyle(.secondary)
          }

          Button {
            guard !isFetchingRemoteClipboard else { return }
            isFetchingRemoteClipboard = true
            Task { @MainActor in
              defer { isFetchingRemoteClipboard = false }
              switch await session.fetchClipboardResult() {
              case .received(let text):
                if let text, !text.isEmpty {
                  localClipboardText = text
                  feedbackMessage = "已读取 Mac 剪贴板。"
                } else {
                  feedbackMessage = "Mac 剪贴板为空。"
                }
              case .timedOut:
                feedbackMessage = "读取 Mac 剪贴板超时，请重试。"
              case .unavailable:
                feedbackMessage = "当前未连接到 Mac。"
              }
            }
          } label: {
            HStack {
              Label("读取 Mac 剪贴板文本", systemImage: "square.and.arrow.down")
              if isFetchingRemoteClipboard {
                Spacer()
                ProgressView()
              }
            }
          }
          .disabled(isFetchingRemoteClipboard)

          if let remoteText = remoteClipboardPreviewText {
            Button {
              exportRemoteDocument = TextFileExportDocument(text: remoteText)
              showExportRemoteTextSheet = true
            } label: {
              Label("导出 Mac 剪贴板为文本文件", systemImage: "doc.text")
            }
          }

          if session.supportsRichClipboard {
            if let remoteImage = session.remoteClipboardImage, let uiImage = remoteImage.uiImage {
              VStack(alignment: .leading, spacing: 8) {
                Image(uiImage: uiImage)
                  .resizable()
                  .scaledToFit()
                  .frame(maxWidth: .infinity, maxHeight: 190)
                  .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                let dimText: String = if let w = remoteImage.info.width, let h = remoteImage.info.height {
                  "\(w) × \(h) · "
                } else {
                  ""
                }
                let formatLabel = remoteImage.info.mime == "image/png" ? "PNG" : "JPEG"
                Text("Mac 剪贴板图片 · \(dimText)\(formatLabel) · \(remoteImage.formattedSize)")
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
              .padding(.vertical, 4)

              Button {
                let utTypeID = remoteImage.info.mime == "image/png" ? UTType.png.identifier : UTType.jpeg.identifier
                UIPasteboard.general.setItems([[utTypeID: remoteImage.data]], options: [:])
                session.clipboardMonitor.noteLocalPasteboardUpdated()
                HapticFeedback.shared.impact(.light)
                feedbackMessage = "已将 Mac 图片复制到 iPhone/iPad 剪贴板。"
              } label: {
                Label("复制到 iPhone/iPad 剪贴板", systemImage: "doc.on.doc")
              }
              .accessibilityIdentifier("copyRemoteImageToPasteboardButton")

              Button {
                let isJPEG = remoteImage.info.mime == "image/jpeg"
                exportRemoteImageDocument = ClipboardImageExportDocument(data: remoteImage.data)
                exportRemoteImageType = isJPEG ? .jpeg : .png
                exportRemoteImageFilename = isJPEG ? "Mac剪贴板图片.jpg" : "Mac剪贴板图片.png"
                showExportRemoteImageSheet = true
              } label: {
                Label("保存图片到「文件」", systemImage: "square.and.arrow.down.on.square")
              }

              Button {
                shareImagePayload = ClipboardImageSharePayload(image: uiImage)
              } label: {
                Label("保存图片 / 系统分享", systemImage: "square.and.arrow.up")
              }
            }

            Button {
              Task { await fetchMacClipboardImage() }
            } label: {
              HStack {
                Label("读取 Mac 剪贴板图片", systemImage: "photo")
                if isFetchingRemoteClipboardImage {
                  Spacer()
                  ProgressView()
                }
              }
            }
            .disabled(isFetchingRemoteClipboardImage || !session.isActiveStreamingSession)
            .accessibilityIdentifier("fetchMacClipboardImageButton")

            Toggle("自动同步 Mac 图片到本机剪贴板", isOn: clipboardImageAutoSyncBinding)
          }
        } header: {
          Text("Mac 剪贴板")
        } footer: {
          if !session.supportsRichClipboard {
            Text("需升级 Mac 端 Veil/PinnaceHost 以开启双向图片剪贴板传输，纯文本与 OCR 仍可正常使用。")
              .font(.footnote)
              .foregroundStyle(.secondary)
          }
        }

        Section("文件与安全批准") {
          if let onOpenFileTransfer {
            Button {
              dismiss()
              onOpenFileTransfer()
            } label: {
              Label("文件传输与富媒体暂存", systemImage: "folder.badge.plus")
            }
          } else {
            NavigationLink {
              FileTransferSheetView(
                session: session,
                service: resolvedTransferService,
                showsCloseButton: false
              )
            } label: {
              Label("文件传输与富媒体暂存", systemImage: "folder.badge.plus")
            }
          }

          if let onOpenMacAuthApproval {
            Button {
              dismiss()
              onOpenMacAuthApproval()
            } label: {
              Label("面容 ID 批准 Mac 密码弹窗", systemImage: "faceid")
            }
          } else {
            NavigationLink {
              MacAuthApprovalSheetView(session: session, showsCloseButton: false)
            } label: {
              Label("面容 ID 批准 Mac 密码弹窗", systemImage: "faceid")
            }
          }
        }

        Section("Mac 快捷复制 / 粘贴") {
          Button {
            sendSelectAllAndCopy()
          } label: {
            Label("全选并复制 (⌘A ⌘C)", systemImage: "doc.on.doc.fill")
          }
          .disabled(isSendingSelectAllCopy)
          .accessibilityIdentifier("selectAllAndCopyButton")

          Button {
            session.sendKeyCombo(modifiers: [Keysym.commandLeft], keysym: UInt32(UnicodeScalar("c").value))
            feedbackMessage = "已向 Mac 发送 ⌘C。"
          } label: {
            Label("在 Mac 执行复制 (⌘C)", systemImage: "doc.on.doc")
          }

          Button {
            session.sendKeyCombo(modifiers: [Keysym.commandLeft], keysym: UInt32(UnicodeScalar("v").value))
            feedbackMessage = "已向 Mac 发送 ⌘V。"
          } label: {
            Label("在 Mac 执行粘贴 (⌘V)", systemImage: "doc.on.clipboard")
          }
        }

        if let feedbackMessage {
          Section {
            Text(feedbackMessage)
              .font(.footnote)
              .foregroundStyle(.secondary)
          }
          .transition(.opacity)
        }
      }
      .animation(VeilMotion.control, value: feedbackMessage)
      .animation(VeilMotion.control, value: screenTextFeedbackMessage)
      .navigationTitle("剪贴板")
      .navigationBarTitleDisplayMode(.inline)
      .navigationDestination(item: $recognizedScreenText) { result in
        ScreenTextSheetView(session: session, result: result)
          .navigationTransition(.zoom(sourceID: "recognizeScreenText", in: screenTextZoomNamespace))
      }
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button {
            dismiss()
          } label: {
            Image(systemName: "xmark")
          }
          .accessibilityLabel("关闭")
        }
      }
      .veilLiquidGlassSheetCanvas()
      .fileImporter(
        isPresented: $showImportTextFilePicker,
        allowedContentTypes: [.item],
        allowsMultipleSelection: false
      ) { result in
        handleImportedTextFile(result)
      }
      .fileExporter(
        isPresented: $showExportRemoteTextSheet,
        document: exportRemoteDocument,
        contentType: .plainText,
        defaultFilename: "Mac剪贴板.txt"
      ) { result in
        switch result {
        case .success:
          feedbackMessage = "已导出 Mac 剪贴板到「文件」。"
        case .failure:
          feedbackMessage = "导出文件失败，请重试。"
        }
      }
      .fileExporter(
        isPresented: $showExportRemoteImageSheet,
        document: exportRemoteImageDocument,
        contentType: exportRemoteImageType,
        defaultFilename: exportRemoteImageFilename
      ) { result in
        exportRemoteImageDocument = nil
        switch result {
        case .success:
          feedbackMessage = "已将 Mac 剪贴板图片保存到「文件」。"
        case .failure(let error):
          if (error as? CocoaError)?.code != .userCancelled {
            feedbackMessage = "保存图片失败，请重试。"
          }
        }
      }
      .sheet(item: $shareImagePayload) { payload in
        ClipboardImageShareSheet(image: payload.image)
          .ignoresSafeArea()
      }
      .onChange(of: selectedPhotoItem) { _, newItem in
        guard let newItem else { return }
        Task {
          if session.supportsRichClipboard {
            await handleSelectedPhotoItemForDirectSend(newItem)
          } else {
            await handleSelectedPhotoItemForOCR(newItem, clearPrimary: true)
          }
        }
      }
      .onChange(of: selectedPhotoForOCRItem) { _, newItem in
        guard let newItem else { return }
        Task { await handleSelectedPhotoItemForOCR(newItem, clearPrimary: false) }
      }
      .onAppear {
        richSnapshot = FileTransferService.captureLocalPasteboardSnapshot()
      }
      #if DEBUG
      .onReceive(NotificationCenter.default.publisher(for: .veilDebugCommand)) { note in
        guard ProcessInfo.processInfo.arguments.contains("-ui-test-hooks"),
              let cmd = note.object as? String
        else { return }
        if cmd == "recognizeScreenText" {
          recognizeScreenText()
        } else if cmd == "selectAllAndCopy" {
          sendSelectAllAndCopy()
        } else if cmd.hasPrefix("dumpScreenTextStats:") {
          let fileName = String(cmd.dropFirst("dumpScreenTextStats:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
          if let result = recognizedScreenText,
             let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
          {
            let payload: [String: String] = [
              "observationCount": "\(result.observationCount)",
              "lineCount": "\(result.lines.count)",
              "charCount": "\(result.fullText.count)",
              "durationSeconds": String(format: "%.4f", result.durationSeconds),
              "fullText": result.fullText,
            ]
            if let data = try? JSONEncoder().encode(payload) {
              let name = fileName.isEmpty ? "screen-text-stats.json" : fileName
              try? data.write(to: docs.appendingPathComponent(name), options: .atomic)
            }
          }
        }
      }
      #endif
    }
  }

  private func recognizeScreenText() {
    guard !isRecognizingScreenText else { return }
    isRecognizingScreenText = true
    screenTextFeedbackMessage = nil

    Task { @MainActor in
      defer { isRecognizingScreenText = false }
      guard let capture = captureScreenPixelBuffer,
            let frame = await ScreenTextRecognizer.captureDisplayedFrameWithRetry(
              capture: capture
            )
      else {
        screenTextFeedbackMessage = "暂时取不到画面，请稍后再试"
        return
      }

      do {
        let result = try await ScreenTextRecognizer.recognizeText(in: frame)
        if result.fullText.isEmpty {
          screenTextFeedbackMessage = "没有识别到文字"
          return
        }
        recognizedScreenText = result
      } catch {
        screenTextFeedbackMessage = "屏幕文字识别失败，请重试"
      }
    }
  }

  private func sendSelectAllAndCopy() {
    guard !isSendingSelectAllCopy else { return }
    isSendingSelectAllCopy = true
    session.sendKeyCombo(modifiers: [Keysym.commandLeft], keysym: UInt32(UnicodeScalar("a").value))
    feedbackMessage = "已向 Mac 发送 ⌘A ⌘C，复制的内容会自动同步到 iPhone 剪贴板"
    Task { @MainActor in
      defer { isSendingSelectAllCopy = false }
      try? await Task.sleep(for: .milliseconds(120))
      session.sendKeyCombo(modifiers: [Keysym.commandLeft], keysym: UInt32(UnicodeScalar("c").value))
    }
  }

  private func handleSelectedPhotoItemForDirectSend(_ item: PhotosPickerItem) async {
    defer { selectedPhotoItem = nil }
    guard let data = try? await item.loadTransferable(type: Data.self),
          let image = UIImage(data: data)
    else {
      feedbackMessage = "未能读取所选相册图片。"
      return
    }
    await sendImageDirectToMac(image, originalData: data)
  }

  private func handleSelectedPhotoItemForOCR(_ item: PhotosPickerItem, clearPrimary: Bool) async {
    defer {
      if clearPrimary {
        selectedPhotoItem = nil
      } else {
        selectedPhotoForOCRItem = nil
      }
    }
    guard let data = try? await item.loadTransferable(type: Data.self),
          let image = UIImage(data: data)
    else {
      feedbackMessage = "未能读取所选相册图片。"
      return
    }
    await recognizeAndSendImageToMac(image, stageCopy: true)
  }

  private func sendImageDirectToMac(_ image: UIImage, originalData: Data?) async {
    guard !isProcessingRichMedia else { return }
    isProcessingRichMedia = true
    defer { isProcessingRichMedia = false }

    switch await session.setClipboardImage(image, originalData: originalData) {
    case .success(let info):
      HapticFeedback.shared.impact(.light)
      let sizeStr = FileTransferService.formatByteCount(UInt64(info.size))
      feedbackMessage = "已将图片（\(sizeStr)）直接写入 Mac 剪贴板。"
    case .failure(let error):
      feedbackMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
  }

  private func fetchMacClipboardImage() async {
    guard !isFetchingRemoteClipboardImage else { return }
    isFetchingRemoteClipboardImage = true
    defer { isFetchingRemoteClipboardImage = false }

    switch await session.fetchClipboardImageResult() {
    case .received(let remote):
      if let remote {
        HapticFeedback.shared.impact(.light)
        feedbackMessage = "已读取 Mac 剪贴板图片（\(remote.formattedSize)）。"
      } else {
        feedbackMessage = "Mac 剪贴板当前没有图片。"
      }
    case .unsupported:
      feedbackMessage = "需升级 Mac 端 Veil/PinnaceHost 以开启双向图片剪贴板传输。"
    case .timedOut:
      feedbackMessage = "读取 Mac 剪贴板图片超时，请重试。"
    case .unavailable:
      feedbackMessage = "当前未连接到 Mac。"
    }
  }

  private func recognizeAndSendImageToMac(_ image: UIImage, stageCopy: Bool) async {
    guard !isProcessingRichMedia else { return }
    isProcessingRichMedia = true
    defer { isProcessingRichMedia = false }

    if stageCopy {
      _ = try? resolvedTransferService.stageImage(image)
    }
    do {
      let result = try await resolvedTransferService.recognizeText(in: image)
      let byteCount = result.fullText.utf8.count
      guard byteCount <= ClipboardSyncMonitor.maxClipboardUTF8Bytes else {
        feedbackMessage = "图片识别文字超过 256 KB 上限，未写入 Mac。"
        return
      }
      localClipboardText = result.fullText
      session.setClipboard(text: result.fullText)
      feedbackMessage = "已识别图片文字（\(result.fullText.count) 字）并写入 Mac 剪贴板。"
    } catch {
      feedbackMessage = error.localizedDescription
    }
  }

  private func handleImportedTextFile(_ result: Result<[URL], Error>) {
    switch result {
    case .success(let urls):
      guard let firstURL = urls.first else { return }
      do {
        let item = try resolvedTransferService.stageImportedFile(from: firstURL)
        if item.canSendTextToMac, case .textFile(let text) = item.kind {
          try resolvedTransferService.sendTextItemToMacClipboard(item, session: session)
          localClipboardText = text
          feedbackMessage = "已将「\(item.fileName)」写入 Mac 剪贴板。"
        } else if session.supportsFileTransfer {
          _ = try resolvedTransferService.startUpload(for: item, session: session)
          feedbackMessage = "已开始发送「\(item.fileName)」到 Mac ~/Downloads/Veil/。"
        } else {
          feedbackMessage = "「\(item.fileName)」不是 200 KB 内纯文本文件，已暂存到本地「文件传输」（需升级 Mac 端以开启二进制传输）。"
        }
      } catch {
        feedbackMessage = error.localizedDescription
      }
    case .failure:
      feedbackMessage = "未能导入所选文件，请重试。"
    }
  }
}
