import CoreMedia
import CoreVideo
import PinnaceProtocol
import XCTest
@testable import PinnaceClient

final class VideoPacketParserTests: XCTestCase {
  func testHEVCKeyframeAndDeltaDecodeToPixelBuffer() throws {
    let encoder = try TestVideoEncoder(codec: .hevc, width: 320, height: 240)
    let parser = VideoPacketParser()

    let keyframe = try encoder.encodeFrame(luma: 180, forceKeyframe: true)
    let keyOutcome = parser.parse(keyframe, codec: .hevc)
    guard case .sample(let keySample, let keyDims) = keyOutcome else {
      return XCTFail("Expected HEVC keyframe sample")
    }
    XCTAssertEqual(keyDims, CGSize(width: 320, height: 240))
    let format = try XCTUnwrap(CMSampleBufferGetFormatDescription(keySample))
    let decoder = try TestPixelDecoder(formatDescription: format)

    let decodedKey = try decoder.decode(keySample)
    XCTAssertEqual(CVPixelBufferGetWidth(decodedKey), 320)
    XCTAssertEqual(CVPixelBufferGetHeight(decodedKey), 240)

    let delta = try encoder.encodeFrame(luma: 120, forceKeyframe: false)
    let deltaOutcome = parser.parse(delta, codec: .hevc)
    guard case .sample(let deltaSample, let deltaDims) = deltaOutcome else {
      return XCTFail("Expected HEVC delta sample")
    }
    XCTAssertEqual(deltaDims, CGSize(width: 320, height: 240))
    let decodedDelta = try decoder.decode(deltaSample)
    XCTAssertEqual(CVPixelBufferGetWidth(decodedDelta), 320)
    XCTAssertEqual(CVPixelBufferGetHeight(decodedDelta), 240)
  }

  func testH264KeyframeAndDeltaDecodeToPixelBuffer() throws {
    let encoder = try TestVideoEncoder(codec: .h264, width: 320, height: 240)
    let parser = VideoPacketParser()

    let keyframe = try encoder.encodeFrame(luma: 200, forceKeyframe: true)
    let keyOutcome = parser.parse(keyframe, codec: .h264)
    guard case .sample(let keySample, let keyDims) = keyOutcome else {
      return XCTFail("Expected H.264 keyframe sample")
    }
    XCTAssertEqual(keyDims, CGSize(width: 320, height: 240))
    let format = try XCTUnwrap(CMSampleBufferGetFormatDescription(keySample))
    let decoder = try TestPixelDecoder(formatDescription: format)

    let decodedKey = try decoder.decode(keySample)
    XCTAssertEqual(CVPixelBufferGetWidth(decodedKey), 320)
    XCTAssertEqual(CVPixelBufferGetHeight(decodedKey), 240)

    let delta = try encoder.encodeFrame(luma: 100, forceKeyframe: false)
    let deltaOutcome = parser.parse(delta, codec: .h264)
    guard case .sample(let deltaSample, _) = deltaOutcome else {
      return XCTFail("Expected H.264 delta sample")
    }
    let decodedDelta = try decoder.decode(deltaSample)
    XCTAssertEqual(CVPixelBufferGetWidth(decodedDelta), 320)
    XCTAssertEqual(CVPixelBufferGetHeight(decodedDelta), 240)
  }

  func testDeltaBeforeKeyframeRequestsKeyframe() throws {
    let encoder = try TestVideoEncoder(codec: .hevc, width: 320, height: 240)
    _ = try encoder.encodeFrame(luma: 200, forceKeyframe: true)
    let deltaOnly = try encoder.encodeFrame(luma: 140, forceKeyframe: false)

    let parser = VideoPacketParser()
    let outcome = parser.parse(deltaOnly, codec: .hevc)
    guard case .needsKeyframe = outcome else {
      return XCTFail("Expected .needsKeyframe when delta arrives first")
    }
  }

  func testMalformedNalLengthDropsSafely() {
    let parser = VideoPacketParser()
    let badPacket = VideoPacket(keyframe: true, sequence: 0, sentAt: 1, nalUnits: Data([0x00, 0x00, 0x05, 0x00, 0x40]))
    let outcome = parser.parse(badPacket, codec: .hevc)
    guard case .dropped = outcome else {
      return XCTFail("Expected .dropped on truncated NAL payload")
    }
  }

  func testEmptyNalKeyframeDoesNotClearWaitingForKeyframeAndResetRequiresFreshIDR() throws {
    let encoder = try TestVideoEncoder(codec: .hevc, width: 320, height: 240)
    let parser = VideoPacketParser()

    // Empty-NAL keyframe before formatDescription returns .needsKeyframe without clearing waitingForKeyframe.
    let emptyKeyframe = VideoPacket(keyframe: true, sequence: 0, sentAt: 1, nalUnits: Data())
    guard case .needsKeyframe = parser.parse(emptyKeyframe, codec: .hevc) else {
      return XCTFail("Expected .needsKeyframe on empty keyframe packet without format description")
    }

    let keyframe = try encoder.encodeFrame(luma: 180, forceKeyframe: true)
    let delta = try encoder.encodeFrame(luma: 140, forceKeyframe: false)
    guard case .needsKeyframe = parser.parse(delta, codec: .hevc) else {
      return XCTFail("Expected .needsKeyframe after empty keyframe")
    }

    guard case .sample = parser.parse(keyframe, codec: .hevc) else {
      return XCTFail("Expected .sample for valid HEVC keyframe")
    }

    // After formatDescription is established, empty-NAL packet is dropped cleanly.
    guard case .dropped = parser.parse(emptyKeyframe, codec: .hevc) else {
      return XCTFail("Expected .dropped on empty keyframe once formatDescription exists")
    }

    // Reconnect reset must enforce fresh IDR gating before any delta sample is emitted.
    parser.reset(waitForKeyframe: true)
    guard case .needsKeyframe = parser.parse(delta, codec: .hevc) else {
      return XCTFail("Expected .needsKeyframe after parser.reset(waitForKeyframe: true)")
    }
  }
}
