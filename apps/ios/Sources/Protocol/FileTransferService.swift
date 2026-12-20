import CoreGraphics
import CryptoKit
import Dispatch
import Foundation
import ImageIO
import Observation
import os
import PinnaceProtocol
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Vision

private let transferLog = Logger(subsystem: "com.veil.client", category: "FileTransfer")

private struct SendableCGImage: @unchecked Sendable {
  let cgImage: CGImage
}

/// Describes exact file transfer & rich clipboard capabilities negotiated for the current session.
public struct FileTransferProtocolCapability: Equatable, Sendable {
  public let protocolVersionLabel: String
  public let supportsPlainTextClipboard: Bool
  public let supportsImageClipboard: Bool
  public let supportsBinaryFileUpload: Bool
  public let supportsBinaryFileDownload: Bool
  public let maxTextClipboardBytes: Int
  public let safeTextFileTransferBytes: Int

  public static let v0_1_4 = FileTransferProtocolCapability(
    protocolVersionLabel: "PinnaceProtocol v0.1.4",
    supportsPlainTextClipboard: true,
    supportsImageClipboard: false,
    supportsBinaryFileUpload: false,
    supportsBinaryFileDownload: false,
    maxTextClipboardBytes: Relay.clientControlLimit,
    safeTextFileTransferBytes: 200_000
  )

  public static func resolved(
    supportsRichClipboard: Bool,
    supportsFileTransfer: Bool
  ) -> FileTransferProtocolCapability {
    guard supportsRichClipboard || supportsFileTransfer else {
      return .v0_1_4
    }
    return FileTransferProtocolCapability(
      protocolVersionLabel: "Veil 扩展协议 v1",
      supportsPlainTextClipboard: true,
      supportsImageClipboard: supportsRichClipboard,
      supportsBinaryFileUpload: supportsFileTransfer,
      supportsBinaryFileDownload: supportsFileTransfer,
      maxTextClipboardBytes: Relay.clientControlLimit,
      safeTextFileTransferBytes: 200_000
    )
  }
}

/// Local staged file/image item managed by `FileTransferService`.
public struct StagedTransferItem: Identifiable, Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    case textFile(utf8Text: String)
    case image(pixelWidth: Int, pixelHeight: Int)
    case binaryFile
  }

  public let id: UUID
  public let fileName: String
  public let contentTypeIdentifier: String
  public let kind: Kind
  public let byteCount: Int
  public let localURL: URL
  public let createdAt: Date
  public var lastActionSummary: String?

  public init(
    id: UUID = UUID(),
    fileName: String,
    contentTypeIdentifier: String,
    kind: Kind,
    byteCount: Int,
    localURL: URL,
    createdAt: Date = .now,
    lastActionSummary: String? = nil
  ) {
    self.id = id
    self.fileName = fileName
    self.contentTypeIdentifier = contentTypeIdentifier
    self.kind = kind
    self.byteCount = byteCount
    self.localURL = localURL
    self.createdAt = createdAt
    self.lastActionSummary = lastActionSummary
  }

  public var canSendTextToMac: Bool {
    if case .textFile(let text) = kind {
      return !text.isEmpty && text.utf8.count <= FileTransferProtocolCapability.v0_1_4.safeTextFileTransferBytes
    }
    return false
  }

  public var formattedSize: String {
    let formatter = ByteCountFormatter()
    formatter.countStyle = .file
    return formatter.string(fromByteCount: Int64(max(0, byteCount)))
  }

  public var kindLabel: String {
    switch kind {
    case .textFile:
      return "文本文件"
    case .image(let w, let h):
      return (w > 0 && h > 0) ? "图片 · \(w)×\(h)" : "图片"
    case .binaryFile:
      if UTType(contentTypeIdentifier)?.conforms(to: .movie) == true {
        return "视频文件"
      }
      return "二进制文件"
    }
  }

  public var systemImageName: String {
    switch kind {
    case .textFile:
      return "doc.text"
    case .image:
      return "photo"
    case .binaryFile:
      if UTType(contentTypeIdentifier)?.conforms(to: .movie) == true {
        return "film"
      }
      return "doc.zipper"
    }
  }
}

/// SwiftUI `FileDocument` wrapper for exporting UTF-8 text files (such as Mac clipboard text) to the iOS Files app.
public struct TextFileExportDocument: FileDocument {
  public static let readableContentTypes: [UTType] = [.plainText]

  public var text: String

  public init(text: String) {
    self.text = text
  }

  public init(configuration: ReadConfiguration) throws {
    guard let data = configuration.file.regularFileContents,
          let decoded = String(data: data, encoding: .utf8)
    else {
      throw CocoaError(.fileReadCorruptFile)
    }
    self.text = decoded
  }

  public func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: Data(text.utf8))
  }
}

/// Low-memory SwiftUI `FileDocument` wrapper for exporting received binary/media files up to 512 MiB to the Files app.
public struct BinaryFileExportDocument: FileDocument, Sendable {
  public static let readableContentTypes: [UTType] = [.item]

  public var fileURL: URL

  public init(fileURL: URL) {
    self.fileURL = fileURL
  }

  public init(configuration: ReadConfiguration) throws {
    throw CocoaError(.featureUnsupported)
  }

  public func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    try FileWrapper(url: fileURL, options: .immediate)
  }
}

/// Snapshot of rich items currently present in `UIPasteboard.general`.
public struct RichLocalPasteboardSnapshot: Equatable {
  public let text: String?
  public let image: UIImage?
  public let imagePixelSize: CGSize?
  public let url: URL?

  public var hasText: Bool { !(text ?? "").isEmpty }
  public var hasImage: Bool { image != nil }
  public var hasURL: Bool { url != nil }
}

public enum FileTransferDirection: String, Equatable, Sendable {
  case upload
  case download

  public var label: String {
    switch self {
    case .upload: "手机 → Mac"
    case .download: "Mac → 手机"
    }
  }
}

public enum FileTransferPhase: Equatable, Sendable {
  case preparing
  case awaitingAck
  case transferring(bytesTransferred: UInt64, totalBytes: UInt64)
  case verifying
  case completed(savedPath: String?, localURL: URL?, sha256: String?)
  case failed(reason: String)
  case cancelled

  public var isActive: Bool {
    switch self {
    case .preparing, .awaitingAck, .transferring, .verifying:
      true
    case .completed, .failed, .cancelled:
      false
    }
  }
}

public struct FileTransferRecord: Identifiable, Equatable, Sendable {
  public let id: String
  public let direction: FileTransferDirection
  public let fileName: String
  public let totalBytes: UInt64
  public let mimeType: String?
  public var phase: FileTransferPhase
  public let startedAt: Date
  public var updatedAt: Date
  public var stagedItemID: UUID?

  public init(
    id: String,
    direction: FileTransferDirection,
    fileName: String,
    totalBytes: UInt64,
    mimeType: String? = nil,
    phase: FileTransferPhase,
    startedAt: Date = .now,
    updatedAt: Date = .now,
    stagedItemID: UUID? = nil
  ) {
    self.id = id
    self.direction = direction
    self.fileName = fileName
    self.totalBytes = totalBytes
    self.mimeType = mimeType
    self.phase = phase
    self.startedAt = startedAt
    self.updatedAt = updatedAt
    self.stagedItemID = stagedItemID
  }

  public var bytesTransferred: UInt64 {
    switch phase {
    case .preparing, .awaitingAck:
      return 0
    case .transferring(let transferred, _):
      return transferred
    case .verifying, .completed:
      return totalBytes
    case .failed, .cancelled:
      return 0
    }
  }

  public var progress: Double {
    switch phase {
    case .preparing, .awaitingAck:
      return 0
    case .transferring(let transferred, let total):
      guard total > 0 else { return 1.0 }
      return min(1.0, max(0.0, Double(transferred) / Double(total)))
    case .verifying, .completed:
      return 1.0
    case .failed, .cancelled:
      return 0
    }
  }

  public var formattedSize: String {
    FileTransferService.formatByteCount(totalBytes)
  }

  public var statusText: String {
    switch phase {
    case .preparing:
      return direction == .upload ? "正在校验文件…" : "正在请求 Mac 文件…"
    case .awaitingAck:
      return "等待 Mac 接收确认…"
    case .transferring(let transferred, let total):
      let sentStr = FileTransferService.formatByteCount(transferred)
      let totalStr = FileTransferService.formatByteCount(total)
      let pct = total > 0 ? Int((Double(transferred) / Double(total) * 100.0).rounded()) : 100
      return "传输中 \(sentStr) / \(totalStr)（\(pct)%）"
    case .verifying:
      return "正在校验完整性…"
    case .completed(let savedPath, _, _):
      if direction == .upload {
        let displayPath = Self.compactDownloadsPath(savedPath) ?? "~/Downloads/Veil/\(fileName)"
        return "已保存至 Mac \(displayPath)"
      }
      return "已接收至本地（SHA-256 校验通过）"
    case .failed(let reason):
      return "失败：\(reason)"
    case .cancelled:
      return "已取消"
    }
  }

  private static func compactDownloadsPath(_ path: String?) -> String? {
    guard let path, !path.isEmpty else { return nil }
    if let range = path.range(of: "/Downloads/Veil/") {
      return "~" + path[range.lowerBound...]
    }
    return path
  }
}

public enum FileTransferError: Error, LocalizedError, Equatable, Sendable {
  case unreadableFile(String)
  case unreadableImage
  case emptyContent
  case fileTooLargeForControlChannel(actualBytes: Int, limitBytes: Int)
  case fileTooLargeForTransfer(actualBytes: UInt64, limitBytes: UInt64)
  case hostUnsupported
  case transferRejected(String)
  case transferFailed(String)
  case checksumMismatch
  case cancelled
  case sessionDisconnected
  case noRecognizedText

  public var errorDescription: String? {
    switch self {
    case .unreadableFile(let name):
      return "无法读取文件「\(name)」。"
    case .unreadableImage:
      return "无法读取或解码该图片。"
    case .emptyContent:
      return "文件内容为空，未执行传输。"
    case .fileTooLargeForControlChannel(let actual, let limit):
      let actualText = FileTransferService.formatByteCount(UInt64(max(0, actual)))
      let limitText = FileTransferService.formatByteCount(UInt64(max(0, limit)))
      return "文本内容大小（\(actualText)）超出控制通道安全上限（\(limitText)）。"
    case .fileTooLargeForTransfer(let actual, let limit):
      let actualText = FileTransferService.formatByteCount(actual)
      let limitText = FileTransferService.formatByteCount(limit)
      return "文件大小（\(actualText)）超出单文件传输上限（\(limitText)）。"
    case .hostUnsupported:
      return "需升级 Mac 端 Veil/PinnaceHost 以开启双向文件传输。"
    case .transferRejected(let reason):
      return "Mac 端拒绝接收：\(reason)"
    case .transferFailed(let reason):
      return "传输失败：\(reason)"
    case .checksumMismatch:
      return "文件校验失败（SHA-256 不匹配）。"
    case .cancelled:
      return "文件传输已取消。"
    case .sessionDisconnected:
      return "当前未连接到 Mac，无法发送数据。"
    case .noRecognizedText:
      return "图片中未识别到可提取的文字。"
    }
  }
}

/// Serialized on `ioQueue` so incoming `Blob.fileChunk` disk writes & SHA-256 hashing stay strictly FIFO off MainActor.
private final class DownloadIOBox: @unchecked Sendable {
  struct ActiveDownload {
    let info: FileTransferInfo
    let tempURL: URL
    let handle: FileHandle
    var nextChunkIndex: UInt32
    var receivedBytes: UInt64
    var hasher: SHA256
    var lastProgressReportAt: ContinuousClock.Instant
  }

  private let fileManager: FileManager
  private let downloadsDirectory: URL
  private var activeDownloads: [String: ActiveDownload] = [:]

  init(fileManager: FileManager = .default, downloadsDirectory: URL) {
    self.fileManager = fileManager
    self.downloadsDirectory = downloadsDirectory
  }

  func startDownload(_ file: FileTransferInfo) -> Result<Void, FileTransferError> {
    guard TransferID.isValid(file.id) else {
      return .failure(.transferFailed("无效传输标识"))
    }
    guard file.size <= Relay.maxFileTransferSize else {
      return .failure(.fileTooLargeForTransfer(actualBytes: file.size, limitBytes: Relay.maxFileTransferSize))
    }
    if let existing = activeDownloads.removeValue(forKey: file.id) {
      cleanup(existing)
    }
    do {
      try fileManager.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)
      let tempURL = downloadsDirectory.appendingPathComponent(".partial-\(file.id).tmp", isDirectory: false)
      if fileManager.fileExists(atPath: tempURL.path) {
        try? fileManager.removeItem(at: tempURL)
      }
      guard fileManager.createFile(atPath: tempURL.path, contents: nil) else {
        return .failure(.transferFailed("无法创建本地临时文件"))
      }
      let handle = try FileHandle(forWritingTo: tempURL)
      activeDownloads[file.id] = ActiveDownload(
        info: file,
        tempURL: tempURL,
        handle: handle,
        nextChunkIndex: 0,
        receivedBytes: 0,
        hasher: SHA256(),
        lastProgressReportAt: .now - .seconds(1)
      )
      return .success(())
    } catch {
      return .failure(.transferFailed(error.localizedDescription))
    }
  }

  enum ChunkOutcome {
    case written(receivedBytes: UInt64, totalBytes: UInt64, shouldNotifyUI: Bool)
    case failed(FileTransferError)
    case ignored
  }

  func appendChunk(transferID: String, chunkIndex: UInt32, data: Data) -> ChunkOutcome {
    guard var active = activeDownloads[transferID] else {
      return .ignored
    }
    guard chunkIndex == active.nextChunkIndex else {
      activeDownloads.removeValue(forKey: transferID)
      cleanup(active)
      return .failed(.transferFailed("分片序号不连续"))
    }
    guard data.count <= Relay.maxFileChunkSize else {
      activeDownloads.removeValue(forKey: transferID)
      cleanup(active)
      return .failed(.transferFailed("分片大小超过协议上限"))
    }
    if data.isEmpty && active.info.size > 0 {
      activeDownloads.removeValue(forKey: transferID)
      cleanup(active)
      return .failed(.transferFailed("收到空分片"))
    }
    let nextBytes = active.receivedBytes + UInt64(data.count)
    guard nextBytes <= active.info.size else {
      activeDownloads.removeValue(forKey: transferID)
      cleanup(active)
      return .failed(.transferFailed("接收字节数超出声明大小"))
    }
    do {
      if !data.isEmpty {
        try active.handle.write(contentsOf: data)
        active.hasher.update(data: data)
      }
      active.nextChunkIndex &+= 1
      active.receivedBytes = nextBytes
      let now = ContinuousClock.now
      let shouldNotify = (nextBytes == active.info.size)
        || (now - active.lastProgressReportAt >= .milliseconds(60))
      if shouldNotify {
        active.lastProgressReportAt = now
      }
      activeDownloads[transferID] = active
      return .written(receivedBytes: nextBytes, totalBytes: active.info.size, shouldNotifyUI: shouldNotify)
    } catch {
      activeDownloads.removeValue(forKey: transferID)
      cleanup(active)
      return .failed(.transferFailed(error.localizedDescription))
    }
  }

  enum CompleteOutcome {
    case finalized(localURL: URL, sha256: String)
    case failed(FileTransferError)
    case notActive
  }

  func completeDownload(id: String, expectedSHA256: String?) -> CompleteOutcome {
    guard let active = activeDownloads.removeValue(forKey: id) else {
      return .notActive
    }
    guard active.receivedBytes == active.info.size else {
      cleanup(active)
      return .failed(.transferFailed("文件传输不完整"))
    }
    let hasher = active.hasher
    let computedHex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
    let expectedHex = expectedSHA256 ?? active.info.sha256
    if let expectedHex {
      let normalized = expectedHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      if normalized != computedHex {
        cleanup(active)
        return .failed(.checksumMismatch)
      }
    }
    do {
      try active.handle.close()
      let sanitized = FileTransferService.sanitizeFileName(active.info.name)
      let destination = FileTransferService.uniqueDestinationURL(
        for: sanitized,
        in: downloadsDirectory,
        fileManager: fileManager
      )
      try fileManager.moveItem(at: active.tempURL, to: destination)
      return .finalized(localURL: destination, sha256: computedHex)
    } catch {
      try? fileManager.removeItem(at: active.tempURL)
      return .failed(.transferFailed(error.localizedDescription))
    }
  }

  func cancelDownload(id: String) -> Bool {
    guard let active = activeDownloads.removeValue(forKey: id) else { return false }
    cleanup(active)
    return true
  }

  func cancelAll() -> [String] {
    let ids = Array(activeDownloads.keys)
    for (_, active) in activeDownloads {
      cleanup(active)
    }
    activeDownloads.removeAll()
    return ids
  }

  private func cleanup(_ active: ActiveDownload) {
    try? active.handle.close()
    try? fileManager.removeItem(at: active.tempURL)
  }
}

/// Client-side staging, bidirectional chunked file transfers (`fileTransfer` Batch A), UTF-8 text-file <-> Mac
/// clipboard transfer, Vision image OCR extraction, and iOS Files/QuickLook/Share export service.
@MainActor
@Observable
public final class FileTransferService {
  private static let ocrQueue = DispatchQueue(label: "com.veil.client.file-image-ocr", qos: .userInitiated)
  private static let knownTextExtensions: Set<String> = [
    "txt", "md", "markdown", "json", "yaml", "yml", "xml", "csv", "tsv", "log",
    "swift", "py", "js", "ts", "tsx", "jsx", "rs", "go", "c", "h", "cpp", "hpp",
    "m", "mm", "sh", "zsh", "bash", "ini", "conf", "cfg", "toml", "html", "css",
    "sql", "env", "gitignore", "plist",
  ]
  private static let knownBinaryExtensions: Set<String> = [
    "zip", "tar", "gz", "tgz", "7z", "rar", "dmg", "pkg", "ipa", "app", "pdf",
    "mp4", "mov", "m4v", "heic", "heif", "png", "jpg", "jpeg", "gif", "webp",
    "m4a", "mp3", "wav", "aac", "bin", "exe", "dylib", "so",
  ]

  public let capability = FileTransferProtocolCapability.v0_1_4
  public private(set) var stagedItems: [StagedTransferItem] = []
  public private(set) var hostFiles: [FileTransferInfo] = []
  public private(set) var transfers: [FileTransferRecord] = []
  public private(set) var isRefreshingHostFiles: Bool = false

  private let stagingDirectory: URL
  private let downloadsDirectory: URL
  @ObservationIgnored
  private let ioQueue = DispatchQueue(label: "com.veil.client.file-transfer-io", qos: .utility)
  @ObservationIgnored
  private let downloadIOBox: DownloadIOBox

  @ObservationIgnored
  private var uploadTasks: [String: Task<Void, Never>] = [:]
  @ObservationIgnored
  private var uploadAckWaiters: [String: CheckedContinuation<(accepted: Bool, reason: String?), Error>] = [:]
  @ObservationIgnored
  private var uploadFinishWaiters: [String: CheckedContinuation<(savedPath: String?, sha256: String?), Error>] = [:]
  @ObservationIgnored
  private var hostFilesRefreshTimeoutTask: Task<Void, Never>?

  public init(stagingDirectory: URL? = nil, downloadsDirectory: URL? = nil) {
    let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    self.stagingDirectory = stagingDirectory
      ?? caches.appendingPathComponent("VeilFileStaging", isDirectory: true)
    let resolvedDownloads = downloadsDirectory
      ?? caches.appendingPathComponent("VeilFileDownloads", isDirectory: true)
    self.downloadsDirectory = resolvedDownloads
    self.downloadIOBox = DownloadIOBox(downloadsDirectory: resolvedDownloads)
  }

  public nonisolated static func formatByteCount(_ bytes: UInt64) -> String {
    let formatter = ByteCountFormatter()
    formatter.countStyle = .file
    return formatter.string(fromByteCount: Int64(clamping: bytes))
  }

  public static func captureLocalPasteboardSnapshot() -> RichLocalPasteboardSnapshot {
    let pb = UIPasteboard.general
    let text = pb.hasStrings ? pb.string : nil
    let image = pb.hasImages ? pb.image : nil
    let url = pb.hasURLs ? pb.url : nil
    let pixelSize: CGSize? = image.map { img in
      if let cg = img.cgImage {
        return CGSize(width: cg.width, height: cg.height)
      }
      return CGSize(width: (img.size.width * img.scale).rounded(), height: (img.size.height * img.scale).rounded())
    }
    return RichLocalPasteboardSnapshot(
      text: text,
      image: image,
      imagePixelSize: pixelSize,
      url: url
    )
  }

  // MARK: - Staging

  @discardableResult
  public func stageImportedFile(from securityScopedURL: URL) throws -> StagedTransferItem {
    let accessed = securityScopedURL.startAccessingSecurityScopedResource()
    defer {
      if accessed {
        securityScopedURL.stopAccessingSecurityScopedResource()
      }
    }

    let rawName = securityScopedURL.lastPathComponent.isEmpty ? "导入文件" : securityScopedURL.lastPathComponent
    let fileName = Self.sanitizeFileName(rawName)
    let resourceValues = try? securityScopedURL.resourceValues(forKeys: [.contentTypeKey, .fileSizeKey, .isRegularFileKey])
    let fileSize = try resolveRegularFileSize(at: securityScopedURL, resourceValues: resourceValues, displayName: fileName)
    guard fileSize <= Relay.maxFileTransferSize else {
      throw FileTransferError.fileTooLargeForTransfer(actualBytes: fileSize, limitBytes: Relay.maxFileTransferSize)
    }

    let id = UUID()
    let destinationURL = try copyStagedFile(from: securityScopedURL, id: id, fileName: fileName)
    let utType = resourceValues?.contentType ?? UTType(filenameExtension: destinationURL.pathExtension)
    let typeID = utType?.identifier ?? UTType.data.identifier
    let ext = destinationURL.pathExtension.lowercased()

    let kind = classifyStagedFile(
      at: destinationURL,
      fileSize: fileSize,
      utType: utType,
      ext: ext
    )

    let item = StagedTransferItem(
      id: id,
      fileName: fileName,
      contentTypeIdentifier: typeID,
      kind: kind,
      byteCount: Int(clamping: fileSize),
      localURL: destinationURL
    )
    stagedItems.insert(item, at: 0)
    return item
  }

  /// Stages a file-backed media item (e.g. from `PhotosPicker` `FileRepresentation`) using streaming disk copy.
  @discardableResult
  public func stageCopiedMediaFile(
    from sourceURL: URL,
    preferredName: String? = nil,
    contentType: UTType? = nil
  ) throws -> StagedTransferItem {
    let rawName = preferredName?.trimmingCharacters(in: .whitespacesAndNewlines)
    let fallbackName = sourceURL.lastPathComponent.isEmpty ? "媒体-\(Self.timestampTag()).dat" : sourceURL.lastPathComponent
    let fileName = Self.sanitizeFileName((rawName?.isEmpty == false ? rawName : nil) ?? fallbackName)
    let resourceValues = try? sourceURL.resourceValues(forKeys: [.contentTypeKey, .fileSizeKey, .isRegularFileKey])
    let fileSize = try resolveRegularFileSize(at: sourceURL, resourceValues: resourceValues, displayName: fileName)
    guard fileSize <= Relay.maxFileTransferSize else {
      throw FileTransferError.fileTooLargeForTransfer(actualBytes: fileSize, limitBytes: Relay.maxFileTransferSize)
    }

    let id = UUID()
    let destinationURL = try copyStagedFile(from: sourceURL, id: id, fileName: fileName)
    let utType = contentType ?? resourceValues?.contentType ?? UTType(filenameExtension: destinationURL.pathExtension)
    let typeID = utType?.identifier ?? UTType.data.identifier
    let ext = destinationURL.pathExtension.lowercased()
    let kind = classifyStagedFile(
      at: destinationURL,
      fileSize: fileSize,
      utType: utType,
      ext: ext
    )

    let item = StagedTransferItem(
      id: id,
      fileName: fileName,
      contentTypeIdentifier: typeID,
      kind: kind,
      byteCount: Int(clamping: fileSize),
      localURL: destinationURL
    )
    stagedItems.insert(item, at: 0)
    return item
  }

  @discardableResult
  public func stageImage(_ image: UIImage, preferredName: String? = nil) throws -> StagedTransferItem {
    guard let pngData = image.pngData() ?? image.jpegData(compressionQuality: 0.92) else {
      throw FileTransferError.unreadableImage
    }
    let id = UUID()
    let rawName = preferredName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let fileName = rawName.isEmpty ? "图片-\(Self.timestampTag()).png" : Self.sanitizeFileName(rawName)
    let destinationURL = try persistStagedData(pngData, id: id, fileName: fileName)
    let size = pixelDimensions(of: image)
    let item = StagedTransferItem(
      id: id,
      fileName: fileName,
      contentTypeIdentifier: UTType.png.identifier,
      kind: .image(pixelWidth: size.width, pixelHeight: size.height),
      byteCount: pngData.count,
      localURL: destinationURL
    )
    stagedItems.insert(item, at: 0)
    return item
  }

  @discardableResult
  public func stageMacClipboardText(_ text: String, hostName: String? = nil) throws -> StagedTransferItem {
    guard !text.isEmpty else {
      throw FileTransferError.emptyContent
    }
    let id = UUID()
    let sanitizedHost = (hostName ?? "Mac")
      .replacingOccurrences(of: "/", with: "-")
      .replacingOccurrences(of: ":", with: "-")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let prefix = sanitizedHost.isEmpty ? "Mac" : sanitizedHost
    let fileName = "\(prefix)-剪贴板-\(Self.timestampTag()).txt"
    let data = Data(text.utf8)
    let destinationURL = try persistStagedData(data, id: id, fileName: fileName)
    let item = StagedTransferItem(
      id: id,
      fileName: fileName,
      contentTypeIdentifier: UTType.plainText.identifier,
      kind: .textFile(utf8Text: text),
      byteCount: data.count,
      localURL: destinationURL,
      lastActionSummary: "已从 Mac 剪贴板保存"
    )
    stagedItems.insert(item, at: 0)
    return item
  }

  // MARK: - Bidirectional Chunked File Transfer (Batch A)

  public func markHostFilesRefreshStarted() {
    isRefreshingHostFiles = true
    hostFilesRefreshTimeoutTask?.cancel()
    hostFilesRefreshTimeoutTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(5))
      guard let self, !Task.isCancelled else { return }
      self.isRefreshingHostFiles = false
    }
  }

  @discardableResult
  public func startUpload(for item: StagedTransferItem, session: PinnaceSessionClient) throws -> String {
    let mime = UTType(item.contentTypeIdentifier)?.preferredMIMEType
      ?? Self.mimeType(for: item.localURL)
    return try startUpload(
      localURL: item.localURL,
      fileName: item.fileName,
      mimeType: mime,
      stagedItemID: item.id,
      session: session
    )
  }

  @discardableResult
  public func startUpload(
    localURL: URL,
    fileName: String,
    mimeType: String? = nil,
    stagedItemID: UUID? = nil,
    session: PinnaceSessionClient
  ) throws -> String {
    guard session.isActiveStreamingSession else {
      throw FileTransferError.sessionDisconnected
    }
    guard session.supportsFileTransfer else {
      throw FileTransferError.hostUnsupported
    }
    let sanitizedName = Self.sanitizeFileName(fileName)
    let resourceValues = try? localURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
    let fileSize = try resolveRegularFileSize(at: localURL, resourceValues: resourceValues, displayName: sanitizedName)
    guard fileSize <= Relay.maxFileTransferSize else {
      throw FileTransferError.fileTooLargeForTransfer(actualBytes: fileSize, limitBytes: Relay.maxFileTransferSize)
    }

    let transferID = "up-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased())"
    let resolvedMime = mimeType ?? Self.mimeType(for: localURL)
    let record = FileTransferRecord(
      id: transferID,
      direction: .upload,
      fileName: sanitizedName,
      totalBytes: fileSize,
      mimeType: resolvedMime,
      phase: .preparing,
      stagedItemID: stagedItemID
    )
    transfers.insert(record, at: 0)

    let chunkSize = Relay.defaultFileChunkSize
    let task = Task { @MainActor [weak self, weak session] in
      guard let self else { return }
      await self.runUploadTask(
        transferID: transferID,
        localURL: localURL,
        fileName: sanitizedName,
        fileSize: fileSize,
        mimeType: resolvedMime,
        chunkSize: chunkSize,
        stagedItemID: stagedItemID,
        session: session
      )
    }
    uploadTasks[transferID] = task
    return transferID
  }

  public func requestHostFileDownload(_ file: FileTransferInfo, session: PinnaceSessionClient) throws {
    guard session.isActiveStreamingSession else {
      throw FileTransferError.sessionDisconnected
    }
    guard session.supportsFileTransfer else {
      throw FileTransferError.hostUnsupported
    }
    guard TransferID.isValid(file.id) else {
      throw FileTransferError.transferFailed("无效文件标识")
    }
    guard file.size <= Relay.maxFileTransferSize else {
      throw FileTransferError.fileTooLargeForTransfer(actualBytes: file.size, limitBytes: Relay.maxFileTransferSize)
    }
    if let existing = transfers.first(where: { $0.id == file.id }), existing.phase.isActive {
      return
    }

    let record = FileTransferRecord(
      id: file.id,
      direction: .download,
      fileName: Self.sanitizeFileName(file.name),
      totalBytes: file.size,
      mimeType: file.mime,
      phase: .preparing
    )
    upsertTransferRecord(record, moveToTop: true)
    session.requestHostFile(id: file.id)
  }

  public func cancelTransfer(id: String, session: PinnaceSessionClient?) {
    if let task = uploadTasks.removeValue(forKey: id) {
      task.cancel()
    }
    if let ackWaiter = uploadAckWaiters.removeValue(forKey: id) {
      ackWaiter.resume(throwing: CancellationError())
    }
    if let finishWaiter = uploadFinishWaiters.removeValue(forKey: id) {
      finishWaiter.resume(throwing: CancellationError())
    }
    let ioBox = downloadIOBox
    ioQueue.async {
      _ = ioBox.cancelDownload(id: id)
    }
    updateTransferPhase(id: id, phase: .cancelled)
    if let session, session.isActiveStreamingSession, session.supportsFileTransfer {
      session.cancelFileTransfer(id: id)
    }
  }

  public func removeTransfer(id: String) {
    if let idx = transfers.firstIndex(where: { $0.id == id }) {
      let record = transfers[idx]
      guard !record.phase.isActive else { return }
      transfers.remove(at: idx)
    }
  }

  public func clearCompletedTransfers() {
    transfers.removeAll { !$0.phase.isActive }
  }

  // MARK: - Protocol Event Handlers (Called FIFO on MainActor)

  public func handleHostFiles(_ files: [FileTransferInfo]) {
    hostFilesRefreshTimeoutTask?.cancel()
    hostFilesRefreshTimeoutTask = nil
    isRefreshingHostFiles = false
    hostFiles = files
  }

  public func handleFileTransferAck(id: String, accepted: Bool, reason: String?) {
    if let waiter = uploadAckWaiters.removeValue(forKey: id) {
      waiter.resume(returning: (accepted: accepted, reason: reason))
      return
    }
    if !accepted {
      updateTransferPhase(id: id, phase: .failed(reason: Self.localizeHostReason(reason)))
    }
  }

  public func handleFileTransferProgress(id: String, bytesTransferred: UInt64) {
    guard let idx = transfers.firstIndex(where: { $0.id == id }) else { return }
    guard case .transferring(let current, let total) = transfers[idx].phase else { return }
    let clamped = min(total, max(current, bytesTransferred))
    if clamped > current {
      transfers[idx].phase = .transferring(bytesTransferred: clamped, totalBytes: total)
      transfers[idx].updatedAt = .now
    }
  }

  public func handleFileTransferStart(_ file: FileTransferInfo) {
    let record = FileTransferRecord(
      id: file.id,
      direction: .download,
      fileName: Self.sanitizeFileName(file.name),
      totalBytes: file.size,
      mimeType: file.mime,
      phase: .transferring(bytesTransferred: 0, totalBytes: file.size)
    )
    upsertTransferRecord(record, moveToTop: true)

    let ioBox = downloadIOBox
    ioQueue.async { [weak self] in
      let outcome = ioBox.startDownload(file)
      if case .failure(let error) = outcome {
        Task { @MainActor [weak self] in
          self?.applyDownloadFailure(id: file.id, reason: error.localizedDescription)
        }
      }
    }
  }

  public func handleFileChunk(transferID: String, chunkIndex: UInt32, data: Data) {
    let ioBox = downloadIOBox
    ioQueue.async { [weak self] in
      switch ioBox.appendChunk(transferID: transferID, chunkIndex: chunkIndex, data: data) {
      case .written(let received, let total, let shouldNotifyUI):
        if shouldNotifyUI {
          Task { @MainActor [weak self] in
            self?.applyDownloadProgress(id: transferID, receivedBytes: received, totalBytes: total)
          }
        }
      case .failed(let error):
        Task { @MainActor [weak self] in
          self?.applyDownloadFailure(id: transferID, reason: error.localizedDescription)
        }
      case .ignored:
        break
      }
    }
  }

  public func handleFileTransferCompleted(id: String, savedPath: String?, sha256: String?) {
    if let finishWaiter = uploadFinishWaiters.removeValue(forKey: id) {
      finishWaiter.resume(returning: (savedPath: savedPath, sha256: sha256))
      return
    }
    if let idx = transfers.firstIndex(where: { $0.id == id }), transfers[idx].direction == .upload {
      // Upload already timed out or moved past awaiting waiter.
      if transfers[idx].phase.isActive {
        transfers[idx].phase = .completed(savedPath: savedPath, localURL: nil, sha256: sha256)
        transfers[idx].updatedAt = .now
      }
      return
    }

    if let idx = transfers.firstIndex(where: { $0.id == id }), case .transferring = transfers[idx].phase {
      transfers[idx].phase = .verifying
      transfers[idx].updatedAt = .now
    }

    let ioBox = downloadIOBox
    ioQueue.async { [weak self] in
      switch ioBox.completeDownload(id: id, expectedSHA256: sha256) {
      case .finalized(let localURL, let computedSHA):
        Task { @MainActor [weak self] in
          self?.applyDownloadCompleted(id: id, localURL: localURL, sha256: computedSHA)
        }
      case .failed(let error):
        Task { @MainActor [weak self] in
          self?.applyDownloadFailure(id: id, reason: error.localizedDescription)
        }
      case .notActive:
        break
      }
    }
  }

  public func handleFileTransferFailed(id: String, reason: String) {
    let localized = Self.localizeHostReason(reason)
    if let ackWaiter = uploadAckWaiters.removeValue(forKey: id) {
      ackWaiter.resume(throwing: FileTransferError.transferRejected(localized))
    }
    if let finishWaiter = uploadFinishWaiters.removeValue(forKey: id) {
      finishWaiter.resume(throwing: FileTransferError.transferFailed(localized))
    }
    if let task = uploadTasks.removeValue(forKey: id) {
      task.cancel()
    }
    let ioBox = downloadIOBox
    ioQueue.async {
      _ = ioBox.cancelDownload(id: id)
    }
    if let idx = transfers.firstIndex(where: { $0.id == id }) {
      if case .cancelled = transfers[idx].phase {
        return
      }
      if reason.lowercased() == "cancelled" {
        transfers[idx].phase = .cancelled
      } else {
        transfers[idx].phase = .failed(reason: localized)
      }
      transfers[idx].updatedAt = .now
    }
  }

  public func handleSessionDisconnected() {
    hostFilesRefreshTimeoutTask?.cancel()
    hostFilesRefreshTimeoutTask = nil
    isRefreshingHostFiles = false
    hostFiles = []

    let tasks = uploadTasks
    uploadTasks.removeAll()
    for (_, task) in tasks {
      task.cancel()
    }

    let acks = uploadAckWaiters
    uploadAckWaiters.removeAll()
    for (_, waiter) in acks {
      waiter.resume(throwing: FileTransferError.sessionDisconnected)
    }

    let finishes = uploadFinishWaiters
    uploadFinishWaiters.removeAll()
    for (_, waiter) in finishes {
      waiter.resume(throwing: FileTransferError.sessionDisconnected)
    }

    let ioBox = downloadIOBox
    ioQueue.async {
      _ = ioBox.cancelAll()
    }

    for idx in transfers.indices where transfers[idx].phase.isActive {
      transfers[idx].phase = .failed(reason: "连接已断开")
      transfers[idx].updatedAt = .now
    }
  }

  // MARK: - Private Upload / Download Orchestration

  private func runUploadTask(
    transferID: String,
    localURL: URL,
    fileName: String,
    fileSize: UInt64,
    mimeType: String?,
    chunkSize: Int,
    stagedItemID: UUID?,
    session: PinnaceSessionClient?
  ) async {
    defer {
      uploadTasks.removeValue(forKey: transferID)
    }
    var didSendStart = false

    do {
      try Task.checkCancellation()
      let sha256Hex = try await Self.computeSHA256Streaming(of: localURL, chunkSize: chunkSize)
      try Task.checkCancellation()
      guard let session, session.isActiveStreamingSession, session.supportsFileTransfer else {
        throw FileTransferError.sessionDisconnected
      }

      updateTransferPhase(id: transferID, phase: .awaitingAck)
      let info = FileTransferInfo(
        id: transferID,
        name: fileName,
        size: fileSize,
        mime: mimeType,
        sha256: sha256Hex,
        chunkSize: UInt32(chunkSize)
      )
      didSendStart = true
      let ack = try await awaitUploadAck(transferID: transferID, info: info, session: session)
      guard ack.accepted else {
        let localized = Self.localizeHostReason(ack.reason)
        updateTransferPhase(id: transferID, phase: .failed(reason: localized))
        return
      }

      try Task.checkCancellation()
      updateTransferPhase(id: transferID, phase: .transferring(bytesTransferred: 0, totalBytes: fileSize))

      let handle = try FileHandle(forReadingFrom: localURL)
      defer { try? handle.close() }

      var chunkIndex: UInt32 = 0
      var bytesSent: UInt64 = 0
      var lastProgressAt = ContinuousClock.now - .seconds(1)

      while true {
        try Task.checkCancellation()
        let chunk = try handle.read(upToCount: chunkSize) ?? Data()
        if chunk.isEmpty { break }
        guard session.isActiveStreamingSession, session.supportsFileTransfer else {
          throw FileTransferError.sessionDisconnected
        }
        try await session.sendFileChunkWithBackpressure(
          transferID: transferID,
          chunkIndex: chunkIndex,
          data: chunk
        )
        chunkIndex &+= 1
        bytesSent += UInt64(chunk.count)

        let now = ContinuousClock.now
        if bytesSent == fileSize || now - lastProgressAt >= .milliseconds(60) {
          lastProgressAt = now
          updateTransferPhase(
            id: transferID,
            phase: .transferring(bytesTransferred: bytesSent, totalBytes: fileSize)
          )
        }
      }

      try Task.checkCancellation()
      guard session.isActiveStreamingSession, session.supportsFileTransfer else {
        throw FileTransferError.sessionDisconnected
      }
      updateTransferPhase(id: transferID, phase: .verifying)

      let completion = try await awaitUploadCompletion(
        transferID: transferID,
        sha256: sha256Hex,
        session: session
      )
      let finalPath = completion.savedPath ?? "~/Downloads/Veil/\(fileName)"
      updateTransferPhase(
        id: transferID,
        phase: .completed(savedPath: finalPath, localURL: localURL, sha256: completion.sha256 ?? sha256Hex)
      )
      if let stagedItemID {
        updateSummary(id: stagedItemID, summary: "已保存至 Mac ~/Downloads/Veil/")
      }
    } catch is CancellationError {
      if didSendStart, let session, session.isActiveStreamingSession, session.supportsFileTransfer {
        session.cancelFileTransfer(id: transferID)
      }
      updateTransferPhase(id: transferID, phase: .cancelled)
    } catch {
      transferLog.error("Upload \(transferID, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
      if didSendStart,
         let session,
         session.isActiveStreamingSession,
         session.supportsFileTransfer,
         !(error is FileTransferError)
      {
        session.cancelFileTransfer(id: transferID)
      }
      let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
      if let current = transfers.first(where: { $0.id == transferID }), case .cancelled = current.phase {
        return
      }
      updateTransferPhase(id: transferID, phase: .failed(reason: message))
    }
  }

  private func awaitUploadAck(
    transferID: String,
    info: FileTransferInfo,
    session: PinnaceSessionClient,
    timeout: Duration = .seconds(15)
  ) async throws -> (accepted: Bool, reason: String?) {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        uploadAckWaiters[transferID] = continuation
        session.sendFileTransferStart(file: info)

        Task { @MainActor [weak self] in
          try? await Task.sleep(for: timeout)
          guard let self, let pending = self.uploadAckWaiters.removeValue(forKey: transferID) else { return }
          pending.resume(throwing: FileTransferError.transferFailed("等待 Mac 响应超时"))
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in
        guard let self, let pending = self.uploadAckWaiters.removeValue(forKey: transferID) else { return }
        pending.resume(throwing: CancellationError())
      }
    }
  }

  private func awaitUploadCompletion(
    transferID: String,
    sha256: String,
    session: PinnaceSessionClient,
    timeout: Duration = .seconds(30)
  ) async throws -> (savedPath: String?, sha256: String?) {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        uploadFinishWaiters[transferID] = continuation
        Task { @MainActor [weak self, weak session] in
          guard let session else {
            if let pending = self?.uploadFinishWaiters.removeValue(forKey: transferID) {
              pending.resume(throwing: FileTransferError.sessionDisconnected)
            }
            return
          }
          do {
            try await session.sendFileTransferFinishWithOrdering(id: transferID, sha256: sha256)
          } catch {
            if let pending = self?.uploadFinishWaiters.removeValue(forKey: transferID) {
              pending.resume(throwing: error)
            }
          }
        }

        Task { @MainActor [weak self] in
          try? await Task.sleep(for: timeout)
          guard let self, let pending = self.uploadFinishWaiters.removeValue(forKey: transferID) else { return }
          pending.resume(throwing: FileTransferError.transferFailed("等待 Mac 完成确认超时"))
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in
        guard let self, let pending = self.uploadFinishWaiters.removeValue(forKey: transferID) else { return }
        pending.resume(throwing: CancellationError())
      }
    }
  }

  private func applyDownloadProgress(id: String, receivedBytes: UInt64, totalBytes: UInt64) {
    guard let idx = transfers.firstIndex(where: { $0.id == id }) else { return }
    guard case .transferring(let current, _) = transfers[idx].phase else { return }
    if receivedBytes >= current {
      transfers[idx].phase = .transferring(bytesTransferred: receivedBytes, totalBytes: totalBytes)
      transfers[idx].updatedAt = .now
    }
  }

  private func applyDownloadCompleted(id: String, localURL: URL, sha256: String) {
    guard let idx = transfers.firstIndex(where: { $0.id == id }) else { return }
    if case .cancelled = transfers[idx].phase { return }
    transfers[idx].phase = .completed(savedPath: nil, localURL: localURL, sha256: sha256)
    transfers[idx].updatedAt = .now
  }

  private func applyDownloadFailure(id: String, reason: String) {
    guard let idx = transfers.firstIndex(where: { $0.id == id }) else { return }
    if case .cancelled = transfers[idx].phase { return }
    if case .completed = transfers[idx].phase { return }
    transfers[idx].phase = .failed(reason: reason)
    transfers[idx].updatedAt = .now
  }

  private func upsertTransferRecord(_ record: FileTransferRecord, moveToTop: Bool) {
    if let idx = transfers.firstIndex(where: { $0.id == record.id }) {
      transfers.remove(at: idx)
    }
    if moveToTop {
      transfers.insert(record, at: 0)
    } else {
      transfers.append(record)
    }
  }

  private func updateTransferPhase(id: String, phase: FileTransferPhase) {
    guard let idx = transfers.firstIndex(where: { $0.id == id }) else { return }
    transfers[idx].phase = phase
    transfers[idx].updatedAt = .now
  }

  // MARK: - v0.1.4 Text Clipboard & OCR Helpers (Preserved)

  public func sendTextItemToMacClipboard(_ item: StagedTransferItem, session: PinnaceSessionClient) throws {
    guard session.isActiveStreamingSession else {
      throw FileTransferError.sessionDisconnected
    }
    guard case .textFile(let text) = item.kind, !text.isEmpty else {
      throw FileTransferError.emptyContent
    }
    let bytes = text.utf8.count
    guard bytes <= capability.safeTextFileTransferBytes else {
      throw FileTransferError.fileTooLargeForControlChannel(
        actualBytes: bytes,
        limitBytes: capability.safeTextFileTransferBytes
      )
    }
    session.setClipboard(text: text)
    updateSummary(id: item.id, summary: "已写入 Mac 剪贴板")
  }

  public func injectTextItemToMac(_ item: StagedTransferItem, session: PinnaceSessionClient) throws {
    guard session.isActiveStreamingSession else {
      throw FileTransferError.sessionDisconnected
    }
    guard case .textFile(let text) = item.kind, !text.isEmpty else {
      throw FileTransferError.emptyContent
    }
    let bytes = text.utf8.count
    guard bytes <= capability.safeTextFileTransferBytes else {
      throw FileTransferError.fileTooLargeForControlChannel(
        actualBytes: bytes,
        limitBytes: capability.safeTextFileTransferBytes
      )
    }
    session.sendText(text)
    updateSummary(id: item.id, summary: "已注入 Mac 输入框")
  }

  public func recognizeText(in image: UIImage) async throws -> ScreenTextRecognitionResult {
    guard let cgImage = resolvedCGImage(from: image) else {
      throw FileTransferError.unreadableImage
    }
    let wrapper = SendableCGImage(cgImage: cgImage)
    let start = ContinuousClock.now
    return try await withCheckedThrowingContinuation { continuation in
      Self.ocrQueue.async {
        do {
          let request = VNRecognizeTextRequest()
          request.recognitionLevel = .accurate
          request.recognitionLanguages = ScreenTextRecognizer.defaultRecognitionLanguages
          request.usesLanguageCorrection = true

          let handler = VNImageRequestHandler(cgImage: wrapper.cgImage, orientation: .up)
          try handler.perform([request])

          let observations: [RecognizedTextObservation] = (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return RecognizedTextObservation(text: trimmed, boundingBox: observation.boundingBox)
          }

          let lines = ScreenTextRecognizer.assembleLines(from: observations)
          let fullText = lines.map(\.text).joined(separator: "\n")
          guard !fullText.isEmpty else {
            continuation.resume(throwing: FileTransferError.noRecognizedText)
            return
          }
          let elapsed = ContinuousClock.now - start
          let durationSeconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
          continuation.resume(
            returning: ScreenTextRecognitionResult(
              fullText: fullText,
              lines: lines,
              observationCount: observations.count,
              durationSeconds: durationSeconds
            )
          )
        } catch {
          continuation.resume(throwing: error)
        }
      }
    }
  }

  public func copyItemToLocalPasteboard(_ item: StagedTransferItem) {
    switch item.kind {
    case .textFile(let text):
      UIPasteboard.general.string = text
      updateSummary(id: item.id, summary: "已复制文本到 iPhone 剪贴板")
    case .image:
      if let data = try? Data(contentsOf: item.localURL), let image = UIImage(data: data) {
        UIPasteboard.general.image = image
        updateSummary(id: item.id, summary: "已复制图片到 iPhone 剪贴板")
      }
    case .binaryFile:
      break
    }
  }

  public func updateSummary(id: UUID, summary: String) {
    guard let idx = stagedItems.firstIndex(where: { $0.id == id }) else { return }
    stagedItems[idx].lastActionSummary = summary
  }

  public func removeItem(id: UUID) {
    guard let idx = stagedItems.firstIndex(where: { $0.id == id }) else { return }
    let removed = stagedItems.remove(at: idx)
    try? FileManager.default.removeItem(at: removed.localURL.deletingLastPathComponent())
  }

  public func clearAll() {
    stagedItems.removeAll()
    try? FileManager.default.removeItem(at: stagingDirectory)
  }

  // MARK: - Private Helpers

  private func resolveRegularFileSize(
    at url: URL,
    resourceValues: URLResourceValues?,
    displayName: String
  ) throws -> UInt64 {
    if let isRegular = resourceValues?.isRegularFile, !isRegular {
      throw FileTransferError.unreadableFile(displayName)
    }
    if let size = resourceValues?.fileSize, size >= 0 {
      return UInt64(size)
    }
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
          let sizeNumber = attrs[.size] as? NSNumber
    else {
      throw FileTransferError.unreadableFile(displayName)
    }
    return sizeNumber.uint64Value
  }

  private func copyStagedFile(from sourceURL: URL, id: UUID, fileName: String) throws -> URL {
    let itemFolder = stagingDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: itemFolder, withIntermediateDirectories: true)
    let destinationURL = itemFolder.appendingPathComponent(fileName)
    if FileManager.default.fileExists(atPath: destinationURL.path) {
      try? FileManager.default.removeItem(at: destinationURL)
    }
    do {
      try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
      return destinationURL
    } catch {
      throw FileTransferError.unreadableFile(fileName)
    }
  }

  private func persistStagedData(_ data: Data, id: UUID, fileName: String) throws -> URL {
    let itemFolder = stagingDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: itemFolder, withIntermediateDirectories: true)
    let fileURL = itemFolder.appendingPathComponent(fileName)
    try data.write(to: fileURL, options: .atomic)
    return fileURL
  }

  private func classifyStagedFile(
    at url: URL,
    fileSize: UInt64,
    utType: UTType?,
    ext: String
  ) -> StagedTransferItem.Kind {
    if utType?.conforms(to: .image) == true, let dims = imageDimensions(at: url) {
      return .image(pixelWidth: dims.width, pixelHeight: dims.height)
    }
    if !Self.knownBinaryExtensions.contains(ext),
       fileSize <= UInt64(capability.safeTextFileTransferBytes),
       let data = try? Data(contentsOf: url),
       let utf8 = decodeSafeUTF8Text(data: data, utType: utType, ext: ext)
    {
      return .textFile(utf8Text: utf8)
    }
    if utType == nil, fileSize <= 32 * 1024 * 1024, let dims = imageDimensions(at: url) {
      return .image(pixelWidth: dims.width, pixelHeight: dims.height)
    }
    return .binaryFile
  }

  private func imageDimensions(at url: URL) -> (width: Int, height: Int)? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = props[kCGImagePropertyPixelWidth] as? Int,
          let height = props[kCGImagePropertyPixelHeight] as? Int,
          width > 0,
          height > 0
    else { return nil }
    return (width, height)
  }

  private func decodeSafeUTF8Text(data: Data, utType: UTType?, ext: String) -> String? {
    let isExplicitTextType = (utType?.conforms(to: .text) == true)
      || (utType?.conforms(to: .sourceCode) == true)
      || (utType?.conforms(to: .json) == true)
      || (utType?.conforms(to: .xml) == true)
      || (utType?.conforms(to: .propertyList) == true)
      || Self.knownTextExtensions.contains(ext)

    if !isExplicitTextType && data.contains(0) {
      return nil
    }
    return String(data: data, encoding: .utf8)
  }

  private func pixelDimensions(of image: UIImage) -> (width: Int, height: Int) {
    if let cg = image.cgImage {
      return (cg.width, cg.height)
    }
    return (
      max(0, Int((image.size.width * image.scale).rounded())),
      max(0, Int((image.size.height * image.scale).rounded()))
    )
  }

  private func resolvedCGImage(from image: UIImage) -> CGImage? {
    if let cg = image.cgImage {
      return cg
    }
    let format = UIGraphicsImageRendererFormat()
    format.scale = image.scale
    let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
    let rendered = renderer.image { _ in
      image.draw(at: .zero)
    }
    return rendered.cgImage
  }

  private static func timestampTag() -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = "HHmmss"
    return formatter.string(from: .now)
  }

  private static func mimeType(for url: URL) -> String? {
    let ext = url.pathExtension
    guard !ext.isEmpty else { return nil }
    return UTType(filenameExtension: ext)?.preferredMIMEType
  }

  nonisolated private static func computeSHA256Streaming(of url: URL, chunkSize: Int) async throws -> String {
    try await Task.detached(priority: .utility) {
      let handle = try FileHandle(forReadingFrom: url)
      defer { try? handle.close() }
      var hasher = SHA256()
      while true {
        try Task.checkCancellation()
        let chunk = try handle.read(upToCount: chunkSize) ?? Data()
        if chunk.isEmpty { break }
        hasher.update(data: chunk)
      }
      return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }.value
  }

  public nonisolated static func sanitizeFileName(_ raw: String) -> String {
    let normalizedSlashes = raw.replacingOccurrences(of: "\\", with: "/")
    let lastComponent = normalizedSlashes
      .split(separator: "/", omittingEmptySubsequences: true)
      .last
      .map(String.init) ?? ""
    let strippedScalars = lastComponent.unicodeScalars.filter { scalar in
      scalar.value >= 0x20 && scalar.value != 0x7F
    }
    var cleaned = String(String.UnicodeScalarView(strippedScalars))
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
      return "file"
    }
    if cleaned.hasPrefix(".") {
      cleaned = "_" + cleaned
    }
    return truncateUTF8(cleaned, maxBytes: 200)
  }

  public nonisolated static func uniqueDestinationURL(
    for sanitizedName: String,
    in directory: URL,
    fileManager: FileManager = .default
  ) -> URL {
    let baseDir = directory.standardizedFileURL
    let initial = baseDir.appendingPathComponent(sanitizedName, isDirectory: false)
    if !fileManager.fileExists(atPath: initial.path) {
      return initial
    }
    let nsName = sanitizedName as NSString
    let ext = nsName.pathExtension
    let stem = nsName.deletingPathExtension
    for index in 1...9_999 {
      let numbered = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
      let candidate = baseDir.appendingPathComponent(numbered, isDirectory: false)
      if !fileManager.fileExists(atPath: candidate.path) {
        return candidate
      }
    }
    let fallbackSuffix = UUID().uuidString.prefix(8).lowercased()
    let fallback = ext.isEmpty ? "\(stem)-\(fallbackSuffix)" : "\(stem)-\(fallbackSuffix).\(ext)"
    return baseDir.appendingPathComponent(fallback, isDirectory: false)
  }

  public nonisolated static func localizeHostReason(_ raw: String?) -> String {
    let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if trimmed.isEmpty { return "未知原因" }
    switch trimmed.lowercased() {
    case "cancelled": return "已取消"
    case "invalid transfer id": return "无效传输标识"
    case "transfer already active": return "该传输已在进行中"
    case "too many concurrent transfers": return "同时传输任务过多，请稍后重试"
    case "file exceeds size limit": return "文件大小超出 512 MB 上限"
    case "invalid chunk size": return "分片大小不符合协议要求"
    case "invalid sha256": return "校验和格式无效"
    case "cannot create destination file": return "Mac 端无法创建目标文件"
    case "unknown transfer": return "Mac 端未找到该传输任务"
    case "incomplete transfer": return "传输字节不完整"
    case "checksum mismatch": return "文件校验失败（SHA-256 不匹配）"
    case "file not available": return "Mac 端文件已不可用或已取消共享"
    case "file unreadable or exceeds limit": return "Mac 端文件不可读或超出 512 MB 上限"
    case "unexpected chunk index": return "分片序号不连续"
    case "chunk exceeds limit": return "分片大小超过协议上限"
    case "empty chunk": return "收到空分片"
    case "received bytes exceed declared size": return "接收字节数超出声明大小"
    default: return trimmed
    }
  }

  private nonisolated static func truncateUTF8(_ name: String, maxBytes: Int) -> String {
    guard name.utf8.count > maxBytes else { return name }
    let nsName = name as NSString
    let ext = nsName.pathExtension
    let dotExt = (!ext.isEmpty && ext.utf8.count <= 32) ? ".\(ext)" : ""
    let stem = dotExt.isEmpty ? name : nsName.deletingPathExtension
    let budget = max(1, maxBytes - dotExt.utf8.count)
    var prefix = ""
    for ch in stem {
      let next = String(ch)
      if prefix.utf8.count + next.utf8.count > budget { break }
      prefix.append(ch)
    }
    let result = prefix + dotExt
    return result.isEmpty ? "file" : result
  }
}
