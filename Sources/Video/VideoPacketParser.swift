import CoreMedia
import CoreVideo
import Foundation
import PinnaceProtocol

public enum VideoPacketParseOutcome: @unchecked Sendable {
  case sample(CMSampleBuffer, dimensions: CGSize)
  case needsKeyframe
  case dropped
}

/// Converts length-prefixed HEVC / H.264 `VideoPacket` payloads into `CMSampleBuffer`s backed by owning `CMBlockBuffer`s.
public final class VideoPacketParser: @unchecked Sendable {
  private let lock = NSLock()
  private var formatDescription: CMVideoFormatDescription?
  private var currentCodec: VideoCodec?
  private var waitingForKeyframe = true
  private var firstSentAtUs: UInt64?
  private var lastPtsUs: Int64 = -1

  public init() {}

  public func reset(waitForKeyframe: Bool = true) {
    lock.withLock {
      formatDescription = nil
      currentCodec = nil
      waitingForKeyframe = waitForKeyframe
      firstSentAtUs = nil
      lastPtsUs = -1
    }
  }

  public var dimensions: CGSize {
    lock.withLock {
      guard let formatDescription else { return .zero }
      let dims = CMVideoFormatDescriptionGetDimensions(formatDescription)
      return CGSize(width: Int(dims.width), height: Int(dims.height))
    }
  }

  public func parse(_ packet: VideoPacket, codec: VideoCodec) -> VideoPacketParseOutcome {
    lock.withLock {
      if currentCodec != codec {
        currentCodec = codec
        formatDescription = nil
        waitingForKeyframe = true
      }

      var parameterSets: [Data] = []
      var sampleData = Data()
      sampleData.reserveCapacity(packet.nalUnits.count)

      let data = packet.nalUnits
      var index = data.startIndex
      while index + 4 <= data.endIndex {
        let len =
          (Int(data[index]) << 24)
          | (Int(data[index + 1]) << 16)
          | (Int(data[index + 2]) << 8)
          | Int(data[index + 3])
        let payloadStart = index + 4
        let payloadEnd = payloadStart + len
        guard len > 0, payloadEnd <= data.endIndex else {
          return .dropped
        }

        let firstByte = data[payloadStart]
        let isParameterSet: Bool
        switch codec {
        case .hevc:
          let nalType = (firstByte >> 1) & 0x3F
          isParameterSet = (nalType == 32 || nalType == 33 || nalType == 34)
        case .h264:
          let nalType = firstByte & 0x1F
          isParameterSet = (nalType == 7 || nalType == 8)
        }

        if isParameterSet {
          parameterSets.append(Data(data[payloadStart..<payloadEnd]))
        } else {
          sampleData.append(contentsOf: data[index..<payloadEnd])
        }
        index = payloadEnd
      }

      if !parameterSets.isEmpty {
        if let newFormat = makeFormatDescription(codec: codec, parameterSets: parameterSets) {
          formatDescription = newFormat
          waitingForKeyframe = false
        }
      }

      if waitingForKeyframe && !packet.keyframe {
        return .needsKeyframe
      }

      guard let activeFormat = formatDescription else {
        waitingForKeyframe = true
        return .needsKeyframe
      }

      guard !sampleData.isEmpty else {
        return .dropped
      }

      if packet.keyframe {
        waitingForKeyframe = false
      }

      let pts = nextPresentationTimestamp(sentAtUs: packet.sentAt)
      guard let sampleBuffer = makeSampleBuffer(
        sampleData: sampleData,
        formatDescription: activeFormat,
        pts: pts,
        isKeyframe: packet.keyframe
      ) else {
        return .dropped
      }

      let dims = CMVideoFormatDescriptionGetDimensions(activeFormat)
      return .sample(sampleBuffer, dimensions: CGSize(width: Int(dims.width), height: Int(dims.height)))
    }
  }

  private func nextPresentationTimestamp(sentAtUs: UInt64) -> CMTime {
    if firstSentAtUs == nil {
      firstSentAtUs = sentAtUs
    }
    let deltaUs: Int64
    if let base = firstSentAtUs, sentAtUs >= base {
      deltaUs = Int64(min(sentAtUs - base, UInt64(Int64.max - 1)))
    } else {
      deltaUs = lastPtsUs + 16_667
    }
    let monotonicUs = max(deltaUs, lastPtsUs + 1)
    lastPtsUs = monotonicUs
    return CMTime(value: monotonicUs, timescale: 1_000_000)
  }

  private func makeFormatDescription(codec: VideoCodec, parameterSets: [Data]) -> CMVideoFormatDescription? {
    switch codec {
    case .hevc:
      guard parameterSets.count >= 2 else { return nil }
      return parameterSets.withContiguousUnsafePointers { pointers, sizes in
        var formatOut: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
          allocator: kCFAllocatorDefault,
          parameterSetCount: pointers.count,
          parameterSetPointers: pointers,
          parameterSetSizes: sizes,
          nalUnitHeaderLength: 4,
          extensions: nil,
          formatDescriptionOut: &formatOut
        )
        return status == noErr ? formatOut : nil
      }

    case .h264:
      guard parameterSets.count >= 2 else { return nil }
      return parameterSets.withContiguousUnsafePointers { pointers, sizes in
        var formatOut: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
          allocator: kCFAllocatorDefault,
          parameterSetCount: pointers.count,
          parameterSetPointers: pointers,
          parameterSetSizes: sizes,
          nalUnitHeaderLength: 4,
          formatDescriptionOut: &formatOut
        )
        return status == noErr ? formatOut : nil
      }
    }
  }

  private func makeSampleBuffer(
    sampleData: Data,
    formatDescription: CMVideoFormatDescription,
    pts: CMTime,
    isKeyframe: Bool
  ) -> CMSampleBuffer? {
    var blockBuffer: CMBlockBuffer?
    let length = sampleData.count
    let allocStatus = CMBlockBufferCreateWithMemoryBlock(
      allocator: kCFAllocatorDefault,
      memoryBlock: nil,
      blockLength: length,
      blockAllocator: kCFAllocatorDefault,
      customBlockSource: nil,
      offsetToData: 0,
      dataLength: length,
      flags: 0,
      blockBufferOut: &blockBuffer
    )
    guard allocStatus == kCMBlockBufferNoErr, let blockBuffer else { return nil }

    let copyStatus = sampleData.withUnsafeBytes { rawBuffer -> OSStatus in
      guard let baseAddress = rawBuffer.baseAddress else { return kCMBlockBufferBadLengthParameterErr }
      return CMBlockBufferReplaceDataBytes(
        with: baseAddress,
        blockBuffer: blockBuffer,
        offsetIntoDestination: 0,
        dataLength: length
      )
    }
    guard copyStatus == kCMBlockBufferNoErr else { return nil }

    var sampleBuffer: CMSampleBuffer?
    var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
    var sampleSize = length
    let createStatus = CMSampleBufferCreateReady(
      allocator: kCFAllocatorDefault,
      dataBuffer: blockBuffer,
      formatDescription: formatDescription,
      sampleCount: 1,
      sampleTimingEntryCount: 1,
      sampleTimingArray: &timing,
      sampleSizeEntryCount: 1,
      sampleSizeArray: &sampleSize,
      sampleBufferOut: &sampleBuffer
    )
    guard createStatus == noErr, let sampleBuffer else { return nil }

    if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true) as? [NSMutableDictionary],
       let dict = attachments.first
    {
      dict[kCMSampleAttachmentKey_DisplayImmediately] = kCFBooleanTrue
      dict[kCMSampleAttachmentKey_NotSync] = isKeyframe ? kCFBooleanFalse : kCFBooleanTrue
    }

    return sampleBuffer
  }
}

private extension Array where Element == Data {
  func withContiguousUnsafePointers<R>(
    _ body: ([UnsafePointer<UInt8>], [Int]) -> R
  ) -> R {
    func recurse(
      index: Int,
      pointers: [UnsafePointer<UInt8>],
      sizes: [Int],
      body: ([UnsafePointer<UInt8>], [Int]) -> R
    ) -> R {
      if index == count {
        return body(pointers, sizes)
      }
      return self[index].withUnsafeBytes { rawBuffer in
        let typed = rawBuffer.bindMemory(to: UInt8.self)
        guard let base = typed.baseAddress else {
          return recurse(index: index + 1, pointers: pointers, sizes: sizes, body: body)
        }
        var nextPointers = pointers
        nextPointers.append(base)
        var nextSizes = sizes
        nextSizes.append(typed.count)
        return recurse(index: index + 1, pointers: nextPointers, sizes: nextSizes, body: body)
      }
    }
    return recurse(index: 0, pointers: [], sizes: [], body: body)
  }
}
