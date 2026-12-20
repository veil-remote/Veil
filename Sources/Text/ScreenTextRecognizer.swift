import CoreGraphics
import CoreVideo
import Foundation
import os
import Vision

private let screenTextLog = Logger(subsystem: "com.veil.client", category: "ScreenText")

/// Sendable snapshot container for a freshly retained `CVPixelBuffer` returned by `AVSampleBufferVideoRenderer.displayedPixelBuffer()`.
public struct CapturedScreenFrame: @unchecked Sendable {
  public let pixelBuffer: CVPixelBuffer

  public init(pixelBuffer: CVPixelBuffer) {
    self.pixelBuffer = pixelBuffer
  }
}

/// A single Vision text observation normalized in Vision coordinates (bottom-left origin, `0...1`).
public struct RecognizedTextObservation: Equatable, Hashable, Sendable {
  public let text: String
  public let boundingBox: CGRect

  public init(text: String, boundingBox: CGRect) {
    self.text = text
    self.boundingBox = boundingBox
  }

  /// Top Y in reading coordinates (`0` at top, `1` at bottom).
  public var readingTopY: CGFloat {
    1.0 - boundingBox.maxY
  }

  /// Vertical center in reading coordinates (`0` at top, `1` at bottom).
  public var readingCenterY: CGFloat {
    1.0 - boundingBox.midY
  }
}

/// A single reading-order text line assembled from horizontally adjacent Vision observations.
public struct ScreenTextLine: Equatable, Hashable, Sendable {
  public let text: String
  public let boundingBox: CGRect

  public init(text: String, boundingBox: CGRect) {
    self.text = text
    self.boundingBox = boundingBox
  }
}

/// Result of recognizing text on the active remote Mac screen.
public struct ScreenTextRecognitionResult: Identifiable, Equatable, Hashable, Sendable {
  public let id: UUID
  public let fullText: String
  public let lines: [ScreenTextLine]
  public let observationCount: Int
  public let durationSeconds: TimeInterval

  public init(
    id: UUID = UUID(),
    fullText: String,
    lines: [ScreenTextLine],
    observationCount: Int,
    durationSeconds: TimeInterval
  ) {
    self.id = id
    self.fullText = fullText
    self.lines = lines
    self.observationCount = observationCount
    self.durationSeconds = durationSeconds
  }
}

/// Performs on-device Vision OCR on decoded Mac frames and assembles observations into reading order.
public enum ScreenTextRecognizer {
  public static let defaultRecognitionLanguages = ["zh-Hans", "en-US"]
  private static let recognitionQueue = DispatchQueue(
    label: "com.veil.client.screen-text-ocr",
    qos: .userInitiated
  )

  /// Retries capturing the currently displayed decoded pixel buffer (e.g. during transient black frames or resize).
  @MainActor
  public static func captureDisplayedPixelBufferWithRetry(
    maxAttempts: Int = 4,
    retryDelay: Duration = .milliseconds(80),
    capture: @MainActor () -> CVPixelBuffer?
  ) async -> CVPixelBuffer? {
    let attempts = max(1, maxAttempts)
    for attempt in 0..<attempts {
      if let buffer = capture() {
        if attempt > 0 {
          screenTextLog.notice("[ocr] Captured frame after retry attempt=\(attempt)")
        }
        return buffer
      }
      if attempt + 1 < attempts {
        try? await Task.sleep(for: retryDelay)
      }
    }
    screenTextLog.notice("[ocr] Failed to capture frame after \(attempts) attempts")
    return nil
  }

  /// Retries capturing the currently displayed decoded frame wrapped as a `Sendable` snapshot for off-MainActor OCR.
  @MainActor
  public static func captureDisplayedFrameWithRetry(
    maxAttempts: Int = 4,
    retryDelay: Duration = .milliseconds(80),
    capture: @MainActor () -> CVPixelBuffer?
  ) async -> CapturedScreenFrame? {
    guard let buffer = await captureDisplayedPixelBufferWithRetry(
      maxAttempts: maxAttempts,
      retryDelay: retryDelay,
      capture: capture
    ) else { return nil }
    return CapturedScreenFrame(pixelBuffer: buffer)
  }

  /// Runs Vision accurate text recognition off the MainActor against a `CapturedScreenFrame`.
  public static func recognizeText(
    in frame: CapturedScreenFrame,
    languages: [String] = defaultRecognitionLanguages
  ) async throws -> ScreenTextRecognitionResult {
    let width = CVPixelBufferGetWidth(frame.pixelBuffer)
    let height = CVPixelBufferGetHeight(frame.pixelBuffer)
    let start = ContinuousClock.now

    return try await withCheckedThrowingContinuation { continuation in
      recognitionQueue.async {
        do {
          let request = VNRecognizeTextRequest()
          request.recognitionLevel = .accurate
          request.recognitionLanguages = languages
          request.usesLanguageCorrection = true

          let handler = VNImageRequestHandler(cvPixelBuffer: frame.pixelBuffer, orientation: .up)
          try handler.perform([request])

          let observations: [RecognizedTextObservation] = (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return RecognizedTextObservation(text: trimmed, boundingBox: observation.boundingBox)
          }

          let lines = assembleLines(from: observations)
          let fullText = lines.map(\.text).joined(separator: "\n")
          let elapsed = ContinuousClock.now - start
          let durationSeconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18

          screenTextLog.notice(
            "[ocr] Completed frame=\(width)x\(height) observations=\(observations.count) lines=\(lines.count) chars=\(fullText.count) elapsed=\(String(format: "%.3f", durationSeconds))s"
          )

          continuation.resume(
            returning: ScreenTextRecognitionResult(
              fullText: fullText,
              lines: lines,
              observationCount: observations.count,
              durationSeconds: durationSeconds
            )
          )
        } catch {
          screenTextLog.error("[ocr] Recognition failed: \(error.localizedDescription, privacy: .public)")
          continuation.resume(throwing: error)
        }
      }
    }
  }

  /// Pure reading-order line assembler: converts Vision bottom-left boxes using `1 - maxY` / vertical center,
  /// groups vertically aligned observations into lines, sorts each line left-to-right (`minX`), and sorts lines top-to-bottom.
  public static func assembleLines(from observations: [RecognizedTextObservation]) -> [ScreenTextLine] {
    struct PreparedObservation {
      let text: String
      let boundingBox: CGRect
      let topY: CGFloat
      let centerY: CGFloat
      let height: CGFloat
      let minX: CGFloat
    }

    struct LineCluster {
      var items: [PreparedObservation]
      var centerY: CGFloat
      var averageHeight: CGFloat
      var boundingBox: CGRect

      mutating func append(_ item: PreparedObservation) {
        let count = CGFloat(items.count)
        let nextCount = count + 1
        centerY = (centerY * count + item.centerY) / nextCount
        averageHeight = (averageHeight * count + item.height) / nextCount
        boundingBox = boundingBox.union(item.boundingBox)
        items.append(item)
      }
    }

    let prepared: [PreparedObservation] = observations.compactMap { observation in
      let trimmed = observation.text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return nil }
      let box = observation.boundingBox
      return PreparedObservation(
        text: trimmed,
        boundingBox: box,
        topY: 1.0 - box.maxY,
        centerY: 1.0 - box.midY,
        height: max(0, box.height),
        minX: box.minX
      )
    }

    guard !prepared.isEmpty else { return [] }

    // Order top-to-bottom by vertical center (tie-broken by `1 - maxY` then `minX`)
    // so horizontally aligned items stay adjacent during single-pass line clustering.
    let sorted = prepared.sorted { lhs, rhs in
      if abs(lhs.centerY - rhs.centerY) > 0.0001 {
        return lhs.centerY < rhs.centerY
      }
      if abs(lhs.topY - rhs.topY) > 0.0001 {
        return lhs.topY < rhs.topY
      }
      return lhs.minX < rhs.minX
    }

    var clusters: [LineCluster] = []
    for item in sorted {
      if var last = clusters.last {
        let minHeight = min(last.averageHeight, item.height)
        let maxHeight = max(last.averageHeight, item.height)
        let referenceHeight = minHeight > 0 ? minHeight : maxHeight
        let tolerance = max(0.003, referenceHeight * 0.65)
        if abs(item.centerY - last.centerY) <= tolerance {
          last.append(item)
          clusters[clusters.count - 1] = last
          continue
        }
      }
      clusters.append(
        LineCluster(
          items: [item],
          centerY: item.centerY,
          averageHeight: item.height,
          boundingBox: item.boundingBox
        )
      )
    }

    // Sort clusters top-to-bottom by top edge (`1 - maxY`) and items within each line left-to-right (`minX`).
    let orderedClusters = clusters.sorted { lhs, rhs in
      let lhsTop = 1.0 - lhs.boundingBox.maxY
      let rhsTop = 1.0 - rhs.boundingBox.maxY
      if abs(lhsTop - rhsTop) > 0.0001 {
        return lhsTop < rhsTop
      }
      return lhs.centerY < rhs.centerY
    }

    return orderedClusters.map { cluster in
      let lineItems = cluster.items.sorted { lhs, rhs in
        if abs(lhs.minX - rhs.minX) > 0.0001 {
          return lhs.minX < rhs.minX
        }
        return lhs.topY < rhs.topY
      }
      let joined = lineItems.map(\.text).joined(separator: " ")
      return ScreenTextLine(text: joined, boundingBox: cluster.boundingBox)
    }
  }

  /// Pure helper joining assembled lines with `"\n"`.
  public static func assembleText(from observations: [RecognizedTextObservation]) -> String {
    assembleLines(from: observations).map(\.text).joined(separator: "\n")
  }
}

/// Clipboard helpers for OCR screen text actions that avoid echoing recognized text back to Mac.
@MainActor
public enum ScreenTextClipboardActions {
  @discardableResult
  public static func copyAll(
    _ text: String,
    to pasteboard: any PasteboardAccessing = SystemPasteboardAccessor.shared,
    monitor: ClipboardSyncMonitor
  ) -> Int {
    monitor.noteSentText(text)
    pasteboard.string = text
    return text.count
  }
}
