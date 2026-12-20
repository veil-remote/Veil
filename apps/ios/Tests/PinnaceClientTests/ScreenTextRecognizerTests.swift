import CoreGraphics
import CoreVideo
import Foundation
import XCTest
@testable import PinnaceClient

@MainActor
private final class MockOCRTestPasteboard: PasteboardAccessing {
  var changeCount: Int = 0
  private var storage: String?

  var string: String? {
    get { storage }
    set {
      storage = newValue
      changeCount += 1
    }
  }

  func simulateUserCopy(_ text: String?) {
    storage = text
    changeCount += 1
  }
}

final class ScreenTextRecognizerTests: XCTestCase {
  func testAssembleLinesConvertsVisionBottomLeftToTopDownAndLeftToRight() {
    // Vision origin is bottom-left: y=0.85 is near the top, y=0.20 is near the bottom.
    // Shuffled input order to verify deterministic reading-order reconstruction.
    let observations: [RecognizedTextObservation] = [
      RecognizedTextObservation(text: "Footer", boundingBox: CGRect(x: 0.10, y: 0.12, width: 0.20, height: 0.03)),
      RecognizedTextObservation(text: "MacBook Pro", boundingBox: CGRect(x: 0.35, y: 0.851, width: 0.30, height: 0.028)),
      RecognizedTextObservation(text: "Alex", boundingBox: CGRect(x: 0.10, y: 0.850, width: 0.12, height: 0.030)),
      RecognizedTextObservation(text: "   ", boundingBox: CGRect(x: 0.50, y: 0.60, width: 0.05, height: 0.02)),
      RecognizedTextObservation(text: "右侧状态", boundingBox: CGRect(x: 0.72, y: 0.502, width: 0.18, height: 0.026)),
      RecognizedTextObservation(text: "文档列表", boundingBox: CGRect(x: 0.10, y: 0.500, width: 0.20, height: 0.028)),
    ]

    let lines = ScreenTextRecognizer.assembleLines(from: observations)
    XCTAssertEqual(lines.map(\.text), [
      "Alex MacBook Pro",
      "文档列表 右侧状态",
      "Footer",
    ])
    XCTAssertEqual(
      ScreenTextRecognizer.assembleText(from: observations),
      "Alex MacBook Pro\n文档列表 右侧状态\nFooter"
    )
  }

  func testAssembleLinesKeepsTightVerticalRowsSeparate() {
    // Two stacked lines with height=0.020 and vertical center distance=0.028 must stay separate.
    let observations: [RecognizedTextObservation] = [
      RecognizedTextObservation(text: "第二行", boundingBox: CGRect(x: 0.10, y: 0.772, width: 0.20, height: 0.020)),
      RecognizedTextObservation(text: "第一行", boundingBox: CGRect(x: 0.10, y: 0.800, width: 0.20, height: 0.020)),
      RecognizedTextObservation(text: "第三行", boundingBox: CGRect(x: 0.10, y: 0.744, width: 0.20, height: 0.020)),
    ]

    let text = ScreenTextRecognizer.assembleText(from: observations)
    XCTAssertEqual(text, "第一行\n第二行\n第三行")
  }

  func testAssembleLinesReturnsEmptyForBlankObservations() {
    let observations: [RecognizedTextObservation] = [
      RecognizedTextObservation(text: " \n\t ", boundingBox: CGRect(x: 0.1, y: 0.5, width: 0.2, height: 0.03)),
    ]
    XCTAssertTrue(ScreenTextRecognizer.assembleLines(from: observations).isEmpty)
    XCTAssertEqual(ScreenTextRecognizer.assembleText(from: observations), "")
  }

  @MainActor
  func testCaptureDisplayedPixelBufferWithRetrySucceedsAndExhaustsCleanly() async throws {
    var pixelBuffer: CVPixelBuffer?
    let status = CVPixelBufferCreate(
      kCFAllocatorDefault,
      16,
      16,
      kCVPixelFormatType_32BGRA,
      nil,
      &pixelBuffer
    )
    XCTAssertEqual(status, kCVReturnSuccess)
    let validBuffer = try XCTUnwrap(pixelBuffer)

    // Succeeds on 3rd attempt after 2 nil black/reconfiguring frames.
    var attemptCount = 0
    let recovered = await ScreenTextRecognizer.captureDisplayedPixelBufferWithRetry(
      maxAttempts: 4,
      retryDelay: .milliseconds(5)
    ) {
      attemptCount += 1
      return attemptCount >= 3 ? validBuffer : nil
    }
    XCTAssertNotNil(recovered)
    XCTAssertEqual(attemptCount, 3)

    // Returns nil when all retries fail.
    var exhaustedAttempts = 0
    let missing = await ScreenTextRecognizer.captureDisplayedPixelBufferWithRetry(
      maxAttempts: 4,
      retryDelay: .milliseconds(5)
    ) {
      exhaustedAttempts += 1
      return nil
    }
    XCTAssertNil(missing)
    XCTAssertEqual(exhaustedAttempts, 4)
  }

  @MainActor
  func testCopyAllScreenTextPreventsEchoBackToMacClipboard() {
    let pasteboard = MockOCRTestPasteboard()
    var sentToMac: [String] = []
    let monitor = ClipboardSyncMonitor(
      pasteboard: pasteboard,
      isAppActive: { true },
      pollIntervalSeconds: 0.05,
      isEnabled: true,
      observeLifecycleNotifications: false
    ) { text in
      sentToMac.append(text)
    }
    monitor.setSessionReady(true)

    let ocrText = "Alex MacBook Pro\n文档列表"
    let charCount = ScreenTextClipboardActions.copyAll(ocrText, to: pasteboard, monitor: monitor)
    XCTAssertEqual(charCount, ocrText.count)
    XCTAssertEqual(pasteboard.string, ocrText)

    // Polling after copying OCR text must NOT push it back to Mac.
    monitor.pollOnce()
    XCTAssertTrue(sentToMac.isEmpty)

    // Subsequent distinct user copy on iPhone still syncs normally.
    pasteboard.simulateUserCopy("用户新复制的内容")
    monitor.pollOnce()
    XCTAssertEqual(sentToMac, ["用户新复制的内容"])

    monitor.setSessionReady(false)
  }
}
