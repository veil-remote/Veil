import CoreMedia
import CoreVideo
import Foundation
import PinnaceProtocol
import UIKit
import VideoToolbox

/// Decodes the first arriving HEVC/H.264 keyframe into a `UIImage` off-MainActor so the zoom transition into
/// `SessionContainerView` already has live desktop pixels on frame 0 (eliminating any black warmup frames).
public enum VideoKeyframeImageDecoder {
  public static func decodeUIImage(packet: VideoPacket, codec: VideoCodec) -> UIImage? {
    guard packet.keyframe else { return nil }

    let parser = VideoPacketParser()
    guard case .sample(let sampleBuffer, _) = parser.parse(packet, codec: codec),
          let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer)
    else {
      return nil
    }

    var decompressionSession: VTDecompressionSession?
    let pixelBufferAttributes: [CFString: Any] = [
      kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
    ]
    let createStatus = VTDecompressionSessionCreate(
      allocator: kCFAllocatorDefault,
      formatDescription: formatDescription,
      decoderSpecification: nil,
      imageBufferAttributes: pixelBufferAttributes as CFDictionary,
      outputCallback: nil,
      decompressionSessionOut: &decompressionSession
    )
    guard createStatus == noErr, let session = decompressionSession else {
      return nil
    }
    defer {
      VTDecompressionSessionInvalidate(session)
    }

    var decodedPixelBuffer: CVPixelBuffer?
    var infoFlags = VTDecodeInfoFlags()
    let decodeStatus = VTDecompressionSessionDecodeFrame(
      session,
      sampleBuffer: sampleBuffer,
      flags: [],
      infoFlagsOut: &infoFlags
    ) { status, _, imageBuffer, _, _ in
      if status == noErr, let imageBuffer {
        decodedPixelBuffer = imageBuffer
      }
    }
    guard decodeStatus == noErr else { return nil }
    VTDecompressionSessionWaitForAsynchronousFrames(session)

    guard let pixelBuffer = decodedPixelBuffer else { return nil }
    var cgImageOut: CGImage?
    let imageStatus = VTCreateCGImageFromCVPixelBuffer(pixelBuffer, options: nil, imageOut: &cgImageOut)
    guard imageStatus == noErr, let cgImage = cgImageOut else {
      return nil
    }
    return UIImage(cgImage: cgImage)
  }
}
