import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Observation
import os
import PinnaceProtocol
import UIKit
import VideoToolbox

private let cameraLog = Logger(subsystem: "com.veil.client", category: "RemoteCamera")

public enum RemoteCameraPosition: String, CaseIterable, Identifiable, Sendable {
  case front
  case back

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .front: "前置摄像头"
    case .back: "后置摄像头"
    }
  }

  fileprivate var avPosition: AVCaptureDevice.Position {
    switch self {
    case .front: .front
    case .back: .back
    }
  }
}

public enum RemoteCameraState: Equatable, Sendable {
  case idle
  case awaitingPermission
  case capturing(position: RemoteCameraPosition, width: Int, height: Int, fps: Int, codec: VideoCodec)
  case failed(CaptureFailure)
}

/// Captures the iPhone camera on demand when the Mac host sends `ControlResponse.captureWanted`,
/// hardware-encodes HEVC/H.264 frames via VideoToolbox, and emits `VideoPacket` frames for `RelayChannel.video`.
@MainActor
@Observable
public final class RemoteCameraCaptureService {
  public var isEnabled: Bool {
    didSet {
      guard isEnabled != oldValue else { return }
      UserDefaults.standard.set(isEnabled, forKey: StreamQualityPreferences.remoteCameraEnabledKey)
      reconcileCaptureState()
    }
  }

  public var preferredPosition: RemoteCameraPosition {
    didSet {
      guard preferredPosition != oldValue else { return }
      UserDefaults.standard.set(preferredPosition.rawValue, forKey: StreamQualityPreferences.remoteCameraPositionKey)
      if activeWant != nil, isEnabled {
        engine.switchPosition(preferredPosition)
      }
    }
  }

  public private(set) var state: RemoteCameraState = .idle
  public private(set) var activeWant: CameraWant?

  @ObservationIgnored public var onEncodedVideoPacket: (@Sendable (VideoPacket) -> Void)?
  @ObservationIgnored public var onCaptureFailed: (@MainActor (CaptureFailure) -> Void)?

  @ObservationIgnored private let engine = CameraCaptureEngine()
  @ObservationIgnored private let observerBag = NotificationObserverBag()
  @ObservationIgnored private var permissionRequestTask: Task<Void, Never>?
  @ObservationIgnored private var captureEpoch: UInt64 = 0

  public init(defaults: UserDefaults = .standard) {
    self.isEnabled = StreamQualityPreferences.isRemoteCameraEnabled(defaults: defaults)
    if let rawPos = defaults.string(forKey: StreamQualityPreferences.remoteCameraPositionKey),
       let pos = RemoteCameraPosition(rawValue: rawPos)
    {
      self.preferredPosition = pos
    } else {
      self.preferredPosition = .front
    }
    installLifecycleObservers()
  }

  /// Handles `ControlResponse.captureWanted(camera:)`.
  public func handleCaptureWanted(_ want: CameraWant?) {
    captureEpoch &+= 1
    activeWant = want
    if want == nil {
      stopCaptureEngine()
      state = .idle
      cameraLog.notice("[camera] Host cleared captureWanted -> idle")
      return
    }
    reconcileCaptureState()
  }

  /// Handles `ControlResponse.requestCameraKeyframe`.
  public func requestKeyframe() {
    engine.requestKeyframe()
  }

  public func setEnabled(_ enabled: Bool) {
    isEnabled = enabled
  }

  public func setPreferredPosition(_ position: RemoteCameraPosition) {
    preferredPosition = position
  }

  public func stopForSessionEnd() {
    captureEpoch &+= 1
    activeWant = nil
    permissionRequestTask?.cancel()
    permissionRequestTask = nil
    stopCaptureEngine()
    state = .idle
  }

  private func installLifecycleObservers() {
    let center = NotificationCenter.default
    var tokens: [NSObjectProtocol] = []

    tokens.append(center.addObserver(
      forName: UIApplication.didEnterBackgroundNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.activeWant != nil else { return }
        self.reconcileCaptureState()
      }
    })

    tokens.append(center.addObserver(
      forName: UIApplication.willEnterForegroundNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.activeWant != nil else { return }
        self.reconcileCaptureState()
      }
    })

    tokens.append(center.addObserver(
      forName: ProcessInfo.thermalStateDidChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.activeWant != nil else { return }
        self.reconcileCaptureState()
      }
    })

    tokens.append(center.addObserver(
      forName: AVCaptureSession.wasInterruptedNotification,
      object: nil,
      queue: .main
    ) { [weak self] note in
      let reasonRaw = (note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? NSNumber)?.intValue
      MainActor.assumeIsolated {
        guard let self, self.activeWant != nil else { return }
        if reasonRaw == AVCaptureSession.InterruptionReason.videoDeviceNotAvailableInBackground.rawValue {
          self.failCapture(with: .background)
        } else {
          self.failCapture(with: .busy)
        }
      }
    })

    tokens.append(center.addObserver(
      forName: AVCaptureSession.interruptionEndedNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.activeWant != nil else { return }
        self.reconcileCaptureState()
      }
    })

    observerBag.replace(tokens)
  }

  private func reconcileCaptureState() {
    guard let want = activeWant else {
      stopCaptureEngine()
      state = .idle
      return
    }

    guard isEnabled else {
      failCapture(with: .off)
      return
    }

    if UIApplication.shared.applicationState == .background {
      failCapture(with: .background)
      return
    }

    if ProcessInfo.processInfo.thermalState == .critical {
      failCapture(with: .thermal)
      return
    }

    guard Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil else {
      cameraLog.error("[camera] Missing NSCameraUsageDescription in Info.plist")
      failCapture(with: .denied)
      return
    }

    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized:
      startCaptureEngine(want: want)
    case .notDetermined:
      state = .awaitingPermission
      let epoch = captureEpoch
      permissionRequestTask?.cancel()
      permissionRequestTask = Task { @MainActor [weak self] in
        let granted = await AVCaptureDevice.requestAccess(for: .video)
        guard let self, !Task.isCancelled, self.captureEpoch == epoch, self.activeWant != nil else { return }
        if granted {
          self.reconcileCaptureState()
        } else {
          self.failCapture(with: .denied)
        }
      }
    case .denied, .restricted:
      failCapture(with: .denied)
    @unknown default:
      failCapture(with: .denied)
    }
  }

  private func failCapture(with reason: CaptureFailure) {
    stopCaptureEngine()
    state = .failed(reason)
    cameraLog.notice("[camera] Capture failed reason=\(String(describing: reason), privacy: .public)")
    onCaptureFailed?(reason)
  }

  private func startCaptureEngine(want: CameraWant) {
    let resolvedCodec: VideoCodec = (want.codecs.isEmpty || want.codecs.contains(.hevc)) ? .hevc : .h264
    let width = Self.evenDimension(want.size.width, fallback: 1280)
    let height = Self.evenDimension(want.size.height, fallback: 720)
    let fps = max(1, min(60, Int(want.fps == 0 ? 30 : want.fps)))
    let epoch = captureEpoch
    let packetHandler = onEncodedVideoPacket

    state = .capturing(position: preferredPosition, width: width, height: height, fps: fps, codec: resolvedCodec)
    engine.start(
      want: want,
      codec: resolvedCodec,
      width: width,
      height: height,
      fps: fps,
      position: preferredPosition,
      onPacket: { packet in
        packetHandler?(packet)
      },
      onActivePositionResolved: { [weak self] actualPosition in
        Task { @MainActor [weak self] in
          guard let self, self.captureEpoch == epoch else { return }
          if case .capturing(_, let w, let h, let f, let c) = self.state {
            self.state = .capturing(position: actualPosition, width: w, height: h, fps: f, codec: c)
          }
        }
      },
      onRuntimeFailure: { [weak self] failure in
        Task { @MainActor [weak self] in
          guard let self, self.captureEpoch == epoch, self.activeWant != nil else { return }
          self.failCapture(with: failure)
        }
      }
    )
  }

  private func stopCaptureEngine() {
    permissionRequestTask?.cancel()
    permissionRequestTask = nil
    engine.stop()
  }

  private static func evenDimension(_ raw: Int, fallback: Int) -> Int {
    let base = raw > 0 ? raw : fallback
    let clamped = max(320, min(1920, base))
    return clamped & ~1
  }
}

private final class NotificationObserverBag: @unchecked Sendable {
  private let lock = NSLock()
  private var tokens: [NSObjectProtocol] = []

  func replace(_ newTokens: [NSObjectProtocol]) {
    let old = lock.withLock { () -> [NSObjectProtocol] in
      let prev = tokens
      tokens = newTokens
      return prev
    }
    for token in old {
      NotificationCenter.default.removeObserver(token)
    }
  }

  deinit {
    let existing = lock.withLock { () -> [NSObjectProtocol] in
      let prev = tokens
      tokens = []
      return prev
    }
    for token in existing {
      NotificationCenter.default.removeObserver(token)
    }
  }
}

/// Serial capture & VideoToolbox hardware encoder pipeline running off MainActor.
private final class CameraCaptureEngine: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
  private let captureQueue = DispatchQueue(label: "com.veil.client.remote-camera", qos: .userInitiated)
  private let stateLock = NSLock()

  private var captureSession: AVCaptureSession?
  private var videoInput: AVCaptureDeviceInput?
  private var videoOutput: AVCaptureVideoDataOutput?
  private var compressionSession: VTCompressionSession?

  private var activeCodec: VideoCodec = .hevc
  private var activeFPS: Int = 30
  private var activeWidth: Int = 1280
  private var activeHeight: Int = 720
  private var activePosition: RemoteCameraPosition = .front
  private var sequence: UInt32 = 0
  private var forceNextKeyframe: Bool = true
  private var inFlightEncodes: Int = 0
  private var sessionGeneration: UInt64 = 0

  private var onPacket: (@Sendable (VideoPacket) -> Void)?
  private var onRuntimeFailure: (@Sendable (CaptureFailure) -> Void)?

  func start(
    want: CameraWant,
    codec: VideoCodec,
    width: Int,
    height: Int,
    fps: Int,
    position: RemoteCameraPosition,
    onPacket: @escaping @Sendable (VideoPacket) -> Void,
    onActivePositionResolved: @escaping @Sendable (RemoteCameraPosition) -> Void,
    onRuntimeFailure: @escaping @Sendable (CaptureFailure) -> Void
  ) {
    _ = want
    let generation = stateLock.withLock { () -> UInt64 in
      sessionGeneration &+= 1
      activeCodec = codec
      activeWidth = width
      activeHeight = height
      activeFPS = fps
      activePosition = position
      sequence = 0
      forceNextKeyframe = true
      inFlightEncodes = 0
      self.onPacket = onPacket
      self.onRuntimeFailure = onRuntimeFailure
      return sessionGeneration
    }

    captureQueue.async { [weak self] in
      guard let self else { return }
      let currentGen = self.stateLock.withLock { self.sessionGeneration }
      guard currentGen == generation else { return }
      self.teardownLockedSessionOnCaptureQueue()
      self.configureAndStartOnCaptureQueue(
        codec: codec,
        width: width,
        height: height,
        fps: fps,
        position: position,
        generation: generation,
        onActivePositionResolved: onActivePositionResolved
      )
    }
  }

  func switchPosition(_ position: RemoteCameraPosition) {
    stateLock.withLock {
      activePosition = position
      forceNextKeyframe = true
    }
    captureQueue.async { [weak self] in
      guard let self, let session = self.captureSession else { return }
      guard let (device, _) = self.resolveCaptureDevice(preferred: position) else { return }
      do {
        let newInput = try AVCaptureDeviceInput(device: device)
        session.beginConfiguration()
        if let existing = self.videoInput {
          session.removeInput(existing)
        }
        if session.canAddInput(newInput) {
          session.addInput(newInput)
          self.videoInput = newInput
          self.configureFrameRate(for: device, targetFPS: self.stateLock.withLock { self.activeFPS })
        } else if let existing = self.videoInput, session.canAddInput(existing) {
          session.addInput(existing)
        }
        if let connection = self.videoOutput?.connection(with: .video) {
          if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = (device.position == .front)
          }
          if connection.isVideoRotationAngleSupported(0) {
            connection.videoRotationAngle = 0
          }
        }
        session.commitConfiguration()
      } catch {
        cameraLog.error("[camera] Failed switching camera position: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  func requestKeyframe() {
    stateLock.withLock {
      forceNextKeyframe = true
    }
  }

  func stop() {
    stateLock.withLock {
      sessionGeneration &+= 1
      onPacket = nil
      onRuntimeFailure = nil
    }
    captureQueue.async { [weak self] in
      self?.teardownLockedSessionOnCaptureQueue()
    }
  }

  private func configureAndStartOnCaptureQueue(
    codec: VideoCodec,
    width: Int,
    height: Int,
    fps: Int,
    position: RemoteCameraPosition,
    generation: UInt64,
    onActivePositionResolved: @escaping @Sendable (RemoteCameraPosition) -> Void
  ) {
    guard let (device, resolvedPosition) = resolveCaptureDevice(preferred: position) else {
      emitFailure(.busy, generation: generation)
      return
    }
    onActivePositionResolved(resolvedPosition)

    let session = AVCaptureSession()
    session.beginConfiguration()
    session.sessionPreset = Self.sessionPreset(width: width, height: height)

    do {
      let input = try AVCaptureDeviceInput(device: device)
      guard session.canAddInput(input) else {
        session.commitConfiguration()
        emitFailure(.busy, generation: generation)
        return
      }
      session.addInput(input)
      self.videoInput = input
    } catch {
      session.commitConfiguration()
      cameraLog.error("[camera] Failed opening capture device: \(error.localizedDescription, privacy: .public)")
      emitFailure(.busy, generation: generation)
      return
    }

    let output = AVCaptureVideoDataOutput()
    output.alwaysDiscardsLateVideoFrames = true
    output.videoSettings = [
      kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
    ]
    output.setSampleBufferDelegate(self, queue: captureQueue)
    guard session.canAddOutput(output) else {
      session.commitConfiguration()
      emitFailure(.busy, generation: generation)
      return
    }
    session.addOutput(output)
    self.videoOutput = output

    if let connection = output.connection(with: .video) {
      if connection.isVideoMirroringSupported {
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = (resolvedPosition == .front)
      }
      if connection.isVideoRotationAngleSupported(0) {
        connection.videoRotationAngle = 0
      }
    }

    session.commitConfiguration()
    configureFrameRate(for: device, targetFPS: fps)

    guard let compression = createCompressionSession(width: width, height: height, fps: fps, codec: codec) else {
      emitFailure(.busy, generation: generation)
      return
    }

    let stillValid = stateLock.withLock { sessionGeneration == generation }
    guard stillValid else {
      VTCompressionSessionInvalidate(compression)
      return
    }

    self.captureSession = session
    self.compressionSession = compression
    session.startRunning()
    cameraLog.notice("[camera] Capture started \(width)x\(height) @ \(fps)fps codec=\(codec == .hevc ? "hevc" : "h264", privacy: .public)")
  }

  private func teardownLockedSessionOnCaptureQueue() {
    if let session = captureSession {
      if session.isRunning {
        session.stopRunning()
      }
      videoOutput?.setSampleBufferDelegate(nil, queue: nil)
      captureSession = nil
      videoInput = nil
      videoOutput = nil
    }
    if let compression = compressionSession {
      VTCompressionSessionCompleteFrames(compression, untilPresentationTimeStamp: .invalid)
      VTCompressionSessionInvalidate(compression)
      compressionSession = nil
    }
    stateLock.withLock {
      inFlightEncodes = 0
    }
  }

  private func resolveCaptureDevice(preferred: RemoteCameraPosition) -> (AVCaptureDevice, RemoteCameraPosition)? {
    let fallback: RemoteCameraPosition = (preferred == .front) ? .back : .front
    for candidate in [preferred, fallback] {
      let discovery = AVCaptureDevice.DiscoverySession(
        deviceTypes: [.builtInWideAngleCamera],
        mediaType: .video,
        position: candidate.avPosition
      )
      if let device = discovery.devices.first {
        return (device, candidate)
      }
    }
    return nil
  }

  private func configureFrameRate(for device: AVCaptureDevice, targetFPS: Int) {
    let ranges = device.activeFormat.videoSupportedFrameRateRanges
    guard let bestRange = ranges.max(by: { $0.maxFrameRate < $1.maxFrameRate }) else { return }
    let clampedFPS = min(max(Double(targetFPS), bestRange.minFrameRate), bestRange.maxFrameRate)
    let duration = CMTime(value: 1, timescale: CMTimeScale(max(1, Int32(clampedFPS.rounded()))))
    do {
      try device.lockForConfiguration()
      device.activeVideoMinFrameDuration = duration
      device.activeVideoMaxFrameDuration = duration
      device.unlockForConfiguration()
    } catch {
      cameraLog.debug("[camera] Could not lock camera fps: \(error.localizedDescription, privacy: .public)")
    }
  }

  private static func sessionPreset(width: Int, height: Int) -> AVCaptureSession.Preset {
    let maxEdge = max(width, height)
    if maxEdge >= 1600 {
      return .hd1920x1080
    }
    if maxEdge >= 960 {
      return .hd1280x720
    }
    return .vga640x480
  }

  private func createCompressionSession(
    width: Int,
    height: Int,
    fps: Int,
    codec: VideoCodec
  ) -> VTCompressionSession? {
    var sessionOut: VTCompressionSession?
    let codecType: CMVideoCodecType = (codec == .hevc) ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
    let status = VTCompressionSessionCreate(
      allocator: kCFAllocatorDefault,
      width: Int32(width),
      height: Int32(height),
      codecType: codecType,
      encoderSpecification: nil,
      imageBufferAttributes: nil,
      compressedDataAllocator: nil,
      outputCallback: nil,
      refcon: nil,
      compressionSessionOut: &sessionOut
    )
    guard status == noErr, let session = sessionOut else {
      cameraLog.error("[camera] VTCompressionSessionCreate failed status=\(status)")
      return nil
    }

    VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
    VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
    VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: fps))
    VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: fps * 2))

    let pixelCount = width * height
    let targetBitrate = pixelCount >= 1_920 * 1_080 ? 4_000_000 : (pixelCount >= 1_280 * 720 ? 2_500_000 : 1_500_000)
    VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: targetBitrate))

    if codec == .h264 {
      VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_High_AutoLevel)
    }

    VTCompressionSessionPrepareToEncodeFrames(session)
    return session
  }

  func captureOutput(
    _ output: AVCaptureOutput,
    didOutput sampleBuffer: CMSampleBuffer,
    from connection: AVCaptureConnection
  ) {
    _ = output
    _ = connection
    guard let compression = compressionSession,
          let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer)
    else { return }

    let (shouldEncode, forceKF, codec, generation) = stateLock.withLock { () -> (Bool, Bool, VideoCodec, UInt64) in
      guard inFlightEncodes < 3, onPacket != nil else {
        return (false, false, activeCodec, sessionGeneration)
      }
      inFlightEncodes += 1
      let kf = forceNextKeyframe
      forceNextKeyframe = false
      return (true, kf, activeCodec, sessionGeneration)
    }
    guard shouldEncode else { return }

    let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
    let duration = CMSampleBufferGetDuration(sampleBuffer)
    let frameProperties: CFDictionary? = forceKF
      ? ([kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary)
      : nil

    let encodeStatus = VTCompressionSessionEncodeFrame(
      compression,
      imageBuffer: pixelBuffer,
      presentationTimeStamp: pts,
      duration: duration,
      frameProperties: frameProperties,
      infoFlagsOut: nil
    ) { [weak self] status, _, encodedSample in
      guard let self else { return }
      defer {
        self.stateLock.withLock {
          self.inFlightEncodes = max(0, self.inFlightEncodes - 1)
        }
      }
      guard status == noErr, let encodedSample else { return }

      var packet: VideoPacket?
      switch codec {
      case .hevc:
        packet = VideoPacket(encoded: encodedSample)
      case .h264:
        packet = Self.makeH264VideoPacket(from: encodedSample)
      }
      guard var finalPacket = packet else { return }

      let (seq, callback) = self.stateLock.withLock { () -> (UInt32?, (@Sendable (VideoPacket) -> Void)?) in
        guard self.sessionGeneration == generation, let onPacket = self.onPacket else {
          return (nil, nil)
        }
        let nextSeq = self.sequence
        self.sequence &+= 1
        return (nextSeq, onPacket)
      }
      guard let seq, let callback else { return }
      finalPacket.sequence = seq
      callback(finalPacket)
    }

    if encodeStatus != noErr {
      stateLock.withLock {
        inFlightEncodes = max(0, inFlightEncodes - 1)
        if forceKF {
          forceNextKeyframe = true
        }
      }
    }
  }

  private static func makeH264VideoPacket(from sampleBuffer: CMSampleBuffer) -> VideoPacket? {
    guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer),
          let format = CMSampleBufferGetFormatDescription(sampleBuffer)
    else { return nil }

    var length = 0
    var pointer: UnsafeMutablePointer<Int8>?
    guard CMBlockBufferGetDataPointer(
      dataBuffer,
      atOffset: 0,
      lengthAtOffsetOut: nil,
      totalLengthOut: &length,
      dataPointerOut: &pointer
    ) == kCMBlockBufferNoErr,
    let pointer,
    length > 0
    else { return nil }

    let sampleData = Data(bytes: pointer, count: length)
    let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]]
    let isNotSync = attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false
    let keyframe = !isNotSync

    var nalUnits = Data()
    if keyframe {
      var paramCount = 0
      CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
        format,
        parameterSetIndex: 0,
        parameterSetPointerOut: nil,
        parameterSetSizeOut: nil,
        parameterSetCountOut: &paramCount,
        nalUnitHeaderLengthOut: nil
      )
      for idx in 0..<paramCount {
        var paramPtr: UnsafePointer<UInt8>?
        var paramSize = 0
        let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
          format,
          parameterSetIndex: idx,
          parameterSetPointerOut: &paramPtr,
          parameterSetSizeOut: &paramSize,
          parameterSetCountOut: nil,
          nalUnitHeaderLengthOut: nil
        )
        guard status == noErr, let paramPtr, paramSize > 0 else { continue }
        var beLen = UInt32(paramSize).bigEndian
        Swift.withUnsafeBytes(of: &beLen) { nalUnits.append(contentsOf: $0) }
        nalUnits.append(paramPtr, count: paramSize)
      }
    }

    let combined = nalUnits.isEmpty ? sampleData : (nalUnits + sampleData)
    let sentAt = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000
    return VideoPacket(keyframe: keyframe, sequence: 0, sentAt: sentAt, nalUnits: combined)
  }

  private func emitFailure(_ reason: CaptureFailure, generation: UInt64) {
    let handler = stateLock.withLock { () -> (@Sendable (CaptureFailure) -> Void)? in
      guard sessionGeneration == generation else { return nil }
      return onRuntimeFailure
    }
    handler?(reason)
  }
}
