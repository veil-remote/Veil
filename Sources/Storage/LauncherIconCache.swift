import CryptoKit
import Foundation
import ImageIO
import PinnaceProtocol
import UIKit

/// Limits concurrent off-MainActor ImageIO decodes while scrolling the App Library.
private actor DecodeConcurrencyGate {
  private let maxConcurrent: Int
  private var active = 0
  private var waiters: [CheckedContinuation<Void, Never>] = []

  init(maxConcurrent: Int) {
    self.maxConcurrent = max(1, maxConcurrent)
  }

  func acquire() async {
    if active < maxConcurrent {
      active += 1
      return
    }
    await withCheckedContinuation { continuation in
      waiters.append(continuation)
    }
  }

  func release() {
    if !waiters.isEmpty {
      let next = waiters.removeFirst()
      next.resume()
    } else {
      active = max(0, active - 1)
    }
  }
}

/// Two-tier (in-memory `NSCache` + persistent disk PNG store) async cache for Mac app icons and window thumbnails.
///
/// Designed for zero main-thread blocking:
/// - `init` performs no disk I/O so session startup / TTFF is unaffected.
/// - `storePNG` stores bytes, wakes pending async page cell waiters, and persists asynchronously on a utility queue.
/// - Decoding uses ImageIO off MainActor behind a bounded concurrency gate.
public final class LauncherIconCache: @unchecked Sendable {
  private let cacheDirectory: URL
  private let decodedIcons = NSCache<NSString, UIImage>()
  private let decodedThumbnails = NSCache<NSNumber, UIImage>()
  private let decodeGate: DecodeConcurrencyGate
  private let lock = NSLock()
  private let diskQueue = DispatchQueue(label: "com.veil.client.iconcache.disk", qos: .utility)

  private var rawPNGs: [String: Data] = [:]
  private var prewarmingKeys: Set<String> = []
  private var diskIndexByHost: [String: [String: String]] = [:]
  private var loadedHosts: Set<String> = []
  private var iconWaiters: [String: [UUID: CheckedContinuation<Data?, Never>]] = [:]

  private var windowThumbnails: [UInt32: Data] = [:]
  private var thumbnailDecodeGenerations: [UInt32: UInt64] = [:]
  private var thumbWaiters: [UInt32: [UUID: CheckedContinuation<Data?, Never>]] = [:]
  private var rejectedThumbnailIDs: Set<UInt32> = []
  #if DEBUG
  private var debugForceRejectAllThumbnails = false
  private var debugForcedRejectedThumbnailIDs: Set<UInt32> = []
  #endif

  private var createdHostDirectories: Set<String> = []
  private var createdThumbDirectories: Set<String> = []
  private var pendingIndexFlushHosts: Set<String> = []
  private var pendingIndexWorkItem: DispatchWorkItem?
  private var cachedLaunchersByHost: [String: LauncherContents] = [:]

  public init(
    cacheDirectory: URL? = nil,
    memoryCountLimit: Int = 180,
    memoryCostLimit: Int = 28 * 1024 * 1024,
    maxConcurrentDecodes: Int = 4
  ) {
    if let cacheDirectory {
      self.cacheDirectory = cacheDirectory
    } else {
      let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        ?? FileManager.default.temporaryDirectory
      self.cacheDirectory = caches.appendingPathComponent("VeilAppIcons", isDirectory: true)
    }
    self.decodedIcons.countLimit = memoryCountLimit
    self.decodedIcons.totalCostLimit = memoryCostLimit
    self.decodedThumbnails.countLimit = 80
    self.decodedThumbnails.totalCostLimit = 24 * 1024 * 1024
    self.decodeGate = DecodeConcurrencyGate(maxConcurrent: maxConcurrentDecodes)
  }

  /// Returns all bundle paths already cached in memory or on disk for `hostKey`.
  /// Invoked only after the deferred launcher fetch timer fires (post-TTFF).
  public func cachedPaths(for hostKey: String) -> [String] {
    let safeHost = Self.sanitizeHostKey(hostKey)
    let (diskEntries, memoryPaths): ([String: String], [String]) = lock.withLock {
      loadIndexLockedIfNeeded(safeHost: safeHost)
      let prefix = "\(safeHost)|"
      let mem = rawPNGs.keys.compactMap { key -> String? in
        guard key.hasPrefix(prefix) else { return nil }
        return String(key.dropFirst(prefix.count))
      }
      return (diskIndexByHost[safeHost] ?? [:], mem)
    }

    var result = Set(memoryPaths)
    let dir = hostDirectory(safeHost: safeHost)
    for (path, fileName) in diskEntries {
      if result.contains(path) { continue }
      if FileManager.default.fileExists(atPath: dir.appendingPathComponent(fileName).path) {
        result.insert(path)
      }
    }
    return Array(result)
  }

  /// Stores the host's latest launcher snapshot in memory and persists it asynchronously per `hostKey`.
  public func storeLauncherContents(_ contents: LauncherContents, for hostKey: String) {
    guard !hostKey.isEmpty else { return }
    let safeHost = Self.sanitizeHostKey(hostKey)
    lock.withLock {
      cachedLaunchersByHost[safeHost] = contents
    }
    let dir = hostDirectory(safeHost: safeHost)
    let fileURL = dir.appendingPathComponent("launcher.json")
    diskQueue.async { [weak self] in
      guard let self else { return }
      self.ensureDirectoryOnDiskQueue(dir, safeHost: safeHost)
      if let data = try? JSONEncoder().encode(contents) {
        try? data.write(to: fileURL, options: .atomic)
      }
    }
  }

  /// O(1) memory-only lookup of the last cached launcher snapshot for `hostKey`.
  public func cachedLauncherContentsMemoryOnly(for hostKey: String) -> LauncherContents? {
    guard !hostKey.isEmpty else { return nil }
    let safeHost = Self.sanitizeHostKey(hostKey)
    return lock.withLock { cachedLaunchersByHost[safeHost] }
  }

  /// Synchronous memory-or-disk lookup of the cached launcher snapshot for `hostKey`.
  public func cachedLauncherContents(for hostKey: String) -> LauncherContents? {
    guard !hostKey.isEmpty else { return nil }
    let safeHost = Self.sanitizeHostKey(hostKey)
    if let mem = lock.withLock({ cachedLaunchersByHost[safeHost] }) {
      return mem
    }
    let fileURL = hostDirectory(safeHost: safeHost).appendingPathComponent("launcher.json")
    guard let data = try? Data(contentsOf: fileURL),
          let decoded = try? JSONDecoder().decode(LauncherContents.self, from: data)
    else {
      return nil
    }
    lock.withLock {
      if cachedLaunchersByHost[safeHost] == nil {
        cachedLaunchersByHost[safeHost] = decoded
      }
    }
    return decoded
  }

  /// Preloads cached launcher metadata, window thumbnails, and visible app icons off MainActor so the App Library
  /// renders immediately with warm assets on connection before the live host payload arrives.
  public func preloadHostLauncherCache(
    for hostKey: String,
    onLauncherLoaded: (@Sendable (LauncherContents) -> Void)? = nil,
    onAssetsWarmed: (@Sendable () -> Void)? = nil
  ) {
    guard !hostKey.isEmpty else { return }
    let safeHost = Self.sanitizeHostKey(hostKey)
    diskQueue.async { [weak self] in
      guard let self else { return }
      let launcher: LauncherContents? = {
        if let mem = self.lock.withLock({ self.cachedLaunchersByHost[safeHost] }) {
          return mem
        }
        let fileURL = self.hostDirectory(safeHost: safeHost).appendingPathComponent("launcher.json")
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(LauncherContents.self, from: data)
        else {
          return nil
        }
        self.lock.withLock {
          if self.cachedLaunchersByHost[safeHost] == nil {
            self.cachedLaunchersByHost[safeHost] = decoded
          }
        }
        return decoded
      }()

      guard let launcher else { return }
      onLauncherLoaded?(launcher)

      var warmedAny = false
      let thumbDir = self.thumbnailsDirectory(safeHost: safeHost)
      for win in launcher.windows {
        let alreadyReady: Bool = self.lock.withLock {
          self.rejectedThumbnailIDs.contains(win.id)
            || self.windowThumbnails[win.id] != nil
        }
        if self.decodedThumbnails.object(forKey: NSNumber(value: win.id)) != nil && alreadyReady {
          continue
        }
        let thumbURL = thumbDir.appendingPathComponent("\(win.id).jpg")
        guard let jpeg = try? Data(contentsOf: thumbURL), !jpeg.isEmpty else { continue }
        let generation: UInt64 = self.lock.withLock {
          if self.windowThumbnails[win.id] == nil {
            self.windowThumbnails[win.id] = jpeg
            let nextGen = (self.thumbnailDecodeGenerations[win.id] ?? 0) &+ 1
            self.thumbnailDecodeGenerations[win.id] = nextGen
            return nextGen
          }
          return self.thumbnailDecodeGenerations[win.id] ?? 0
        }
        if self.decodedThumbnails.object(forKey: NSNumber(value: win.id)) == nil,
           let decoded = Self.decodeImage(data: jpeg, maxPixelSize: 360)
        {
          if Self.isDegenerateBlankThumbnail(decoded) {
            self.lock.withLock {
              if self.thumbnailDecodeGenerations[win.id] == generation {
                self.rejectedThumbnailIDs.insert(win.id)
              }
            }
          } else {
            let stillValid = self.lock.withLock {
              self.thumbnailDecodeGenerations[win.id] == generation && !self.rejectedThumbnailIDs.contains(win.id)
            }
            if stillValid {
              self.decodedThumbnails.setObject(
                decoded,
                forKey: NSNumber(value: win.id),
                cost: Self.pixelCost(for: decoded)
              )
              warmedAny = true
            }
          }
        }
      }

      var warmPaths: [String] = []
      var seen = Set<String>()
      for dockApp in launcher.dock where seen.insert(dockApp.path).inserted {
        warmPaths.append(dockApp.path)
      }
      for win in launcher.windows {
        if let path = win.appPath, !path.isEmpty, seen.insert(path).inserted {
          warmPaths.append(path)
        }
      }
      for app in launcher.apps.prefix(24) where seen.insert(app.path).inserted {
        warmPaths.append(app.path)
      }

      let dir = self.hostDirectory(safeHost: safeHost)
      for path in warmPaths {
        let key = Self.cacheKey(safeHost: safeHost, path: path)
        if self.decodedIcons.object(forKey: key as NSString) != nil { continue }
        let memPNG = self.lock.withLock { self.rawPNGs[key] }
        let pngData = memPNG ?? (try? Data(contentsOf: dir.appendingPathComponent(Self.iconFileName(forPath: path))))
        guard let pngData, !pngData.isEmpty,
              let decoded = Self.decodeImage(data: pngData, maxPixelSize: 160)
        else {
          continue
        }
        self.lock.withLock {
          if self.rawPNGs[key] == nil {
            self.rawPNGs[key] = pngData
          }
        }
        self.decodedIcons.setObject(decoded, forKey: key as NSString, cost: Self.pixelCost(for: decoded))
        warmedAny = true
      }

      if warmedAny {
        onAssetsWarmed?()
      }
    }
  }

  /// Synchronous raw PNG bytes lookup from memory or disk cache (used for exact icon-hash deduplication).
  public func cachedRawPNG(forPath path: String, hostKey: String) -> Data? {
    guard !path.isEmpty else { return nil }
    let safeHost = Self.sanitizeHostKey(hostKey)
    let key = Self.cacheKey(safeHost: safeHost, path: path)
    if let mem = lock.withLock({ rawPNGs[key] }) {
      return mem
    }
    let fileURL = hostDirectory(safeHost: safeHost).appendingPathComponent(Self.iconFileName(forPath: path))
    guard let disk = try? Data(contentsOf: fileURL), !disk.isEmpty else { return nil }
    lock.withLock {
      if rawPNGs[key] == nil {
        rawPNGs[key] = disk
      }
    }
    return disk
  }

  /// Stores incoming PNG bytes, immediately wakes any visible grid cells waiting on `path`, and persists off MainActor.
  public func storePNG(_ png: Data, forPath path: String, hostKey: String) {
    guard !png.isEmpty, !path.isEmpty else { return }
    let safeHost = Self.sanitizeHostKey(hostKey)
    let key = Self.cacheKey(safeHost: safeHost, path: path)
    let fileName = Self.iconFileName(forPath: path)

    let waitersToResume: [CheckedContinuation<Data?, Never>] = lock.withLock {
      loadIndexLockedIfNeeded(safeHost: safeHost)
      rawPNGs[key] = png
      var index = diskIndexByHost[safeHost] ?? [:]
      index[path] = fileName
      diskIndexByHost[safeHost] = index
      guard let waiters = iconWaiters.removeValue(forKey: key) else { return [] }
      return Array(waiters.values)
    }

    for continuation in waitersToResume {
      continuation.resume(returning: png)
    }

    let dir = hostDirectory(safeHost: safeHost)
    let fileURL = dir.appendingPathComponent(fileName)
    diskQueue.async { [weak self] in
      guard let self else { return }
      self.ensureDirectoryOnDiskQueue(dir, safeHost: safeHost)
      try? png.write(to: fileURL, options: .atomic)
      self.scheduleIndexFlushOnDiskQueue(safeHost: safeHost)
    }
  }

  /// Synchronous `NSCache` lookup for zero-flicker rendering when an icon has already been decoded.
  public func cachedImage(forPath path: String, hostKey: String) -> UIImage? {
    let key = Self.cacheKey(safeHost: Self.sanitizeHostKey(hostKey), path: path)
    return decodedIcons.object(forKey: key as NSString)
  }

  /// Strictly O(1) memory-only (`decodedIcons` `NSCache`) lookup for main-thread hot paths such as `resizeMaskPresentationContent`.
  /// Never performs disk I/O or synchronous image decoding on the caller thread; on a miss, returns `nil` immediately
  /// and triggers an asynchronous background prewarm from memory/disk PNG data into `decodedIcons`.
  public func cachedImageMemoryOnly(
    forPath path: String,
    hostKey: String,
    prewarmIfMissed: Bool = true,
    maxPixelSize: Int = 160,
    onPrewarmed: (@Sendable () -> Void)? = nil
  ) -> UIImage? {
    guard !path.isEmpty else { return nil }
    let safeHost = Self.sanitizeHostKey(hostKey)
    let key = Self.cacheKey(safeHost: safeHost, path: path)
    if let cached = decodedIcons.object(forKey: key as NSString) {
      return cached
    }
    guard prewarmIfMissed else { return nil }

    let (shouldPrewarm, inMemoryPNG): (Bool, Data?) = lock.withLock {
      let inserted = prewarmingKeys.insert(key).inserted
      return (inserted, rawPNGs[key])
    }
    guard shouldPrewarm else { return nil }

    let fileURL = hostDirectory(safeHost: safeHost).appendingPathComponent(Self.iconFileName(forPath: path))
    diskQueue.async { [weak self] in
      guard let self else { return }
      defer {
        self.lock.withLock {
          _ = self.prewarmingKeys.remove(key)
        }
      }
      let pngData = inMemoryPNG ?? (try? Data(contentsOf: fileURL))
      guard let pngData, !pngData.isEmpty,
            let decoded = Self.decodeImage(data: pngData, maxPixelSize: maxPixelSize)
      else {
        return
      }
      self.lock.withLock {
        if self.rawPNGs[key] == nil {
          self.rawPNGs[key] = pngData
        }
      }
      self.decodedIcons.setObject(decoded, forKey: key as NSString, cost: Self.pixelCost(for: decoded))
      onPrewarmed?()
    }
    return nil
  }

  /// Strictly local (zero network request) synchronous icon lookup for lightweight overlays such as the resize mask:
  /// checks decoded `NSCache`, then in-memory `rawPNGs`, then on-disk cached PNG file.
  public func cachedImageImmediate(
    forPath path: String,
    hostKey: String,
    maxPixelSize: Int = 160
  ) -> UIImage? {
    guard !path.isEmpty else { return nil }
    let safeHost = Self.sanitizeHostKey(hostKey)
    let key = Self.cacheKey(safeHost: safeHost, path: path)
    if let cached = decodedIcons.object(forKey: key as NSString) {
      return cached
    }

    let data: Data?
    if let mem = lock.withLock({ rawPNGs[key] }) {
      data = mem
    } else {
      let fileURL = hostDirectory(safeHost: safeHost).appendingPathComponent(Self.iconFileName(forPath: path))
      data = try? Data(contentsOf: fileURL)
    }

    guard let data, !data.isEmpty, let decoded = Self.decodeImage(data: data, maxPixelSize: maxPixelSize) else {
      return nil
    }
    decodedIcons.setObject(decoded, forKey: key as NSString, cost: Self.pixelCost(for: decoded))
    return decoded
  }

  /// Loads from memory/disk or awaits arrival from the host blob stream, then decodes off MainActor.
  public func loadOrAwaitImage(
    forPath path: String,
    hostKey: String,
    maxPixelSize: Int = 160
  ) async -> UIImage? {
    guard !path.isEmpty else { return nil }
    let safeHost = Self.sanitizeHostKey(hostKey)
    let key = Self.cacheKey(safeHost: safeHost, path: path)

    if let cached = decodedIcons.object(forKey: key as NSString) {
      return cached
    }

    let data: Data?
    if let inMemory = lock.withLock({ rawPNGs[key] }) {
      data = inMemory
    } else if let diskData = await loadDiskPNG(safeHost: safeHost, path: path) {
      lock.withLock {
        if rawPNGs[key] == nil {
          rawPNGs[key] = diskData
        }
      }
      data = diskData
    } else {
      data = await waitForIconData(key: key)
    }

    guard let data, !data.isEmpty, !Task.isCancelled else { return nil }

    await decodeGate.acquire()
    if Task.isCancelled {
      await decodeGate.release()
      return nil
    }
    let decoded = await Task.detached(priority: .userInitiated) {
      Self.decodeImage(data: data, maxPixelSize: maxPixelSize)
    }.value
    await decodeGate.release()

    guard let decoded, !Task.isCancelled else { return nil }
    decodedIcons.setObject(decoded, forKey: key as NSString, cost: Self.pixelCost(for: decoded))
    return decoded
  }

  /// Pre-decodes already-received icons for upcoming grid pages at `.utility` priority without blocking on missing icons.
  @discardableResult
  public func prefetchPage(paths: [String], hostKey: String, maxPixelSize: Int = 160) -> Task<Void, Never> {
    let safeHost = Self.sanitizeHostKey(hostKey)
    return Task.detached(priority: .utility) { [weak self] in
      guard let self else { return }
      for path in paths {
        if Task.isCancelled { return }
        let key = Self.cacheKey(safeHost: safeHost, path: path)
        if self.decodedIcons.object(forKey: key as NSString) != nil { continue }

        let data: Data? = self.lock.withLock { self.rawPNGs[key] }
          ?? (try? Data(contentsOf: self.hostDirectory(safeHost: safeHost).appendingPathComponent(Self.iconFileName(forPath: path))))
        guard let data, !data.isEmpty, !Task.isCancelled else { continue }

        await self.decodeGate.acquire()
        if Task.isCancelled {
          await self.decodeGate.release()
          return
        }
        let decoded = Self.decodeImage(data: data, maxPixelSize: maxPixelSize)
        await self.decodeGate.release()
        if let decoded {
          self.decodedIcons.setObject(decoded, forKey: key as NSString, cost: Self.pixelCost(for: decoded))
        }
      }
    }
  }

  // MARK: - Window Thumbnails

  public func storeWindowThumbnail(
    _ jpeg: Data,
    for windowID: UInt32,
    hostKey: String? = nil,
    onDecoded: (@Sendable () -> Void)? = nil
  ) {
    guard !jpeg.isEmpty else { return }
    let (generation, waitersToResume): (UInt64, [CheckedContinuation<Data?, Never>]) = lock.withLock {
      rejectedThumbnailIDs.remove(windowID)
      windowThumbnails[windowID] = jpeg
      let nextGeneration = (thumbnailDecodeGenerations[windowID] ?? 0) &+ 1
      thumbnailDecodeGenerations[windowID] = nextGeneration
      guard let waiters = thumbWaiters.removeValue(forKey: windowID) else {
        return (nextGeneration, [])
      }
      return (nextGeneration, Array(waiters.values))
    }
    for continuation in waitersToResume {
      continuation.resume(returning: jpeg)
    }
    if let hostKey, !hostKey.isEmpty {
      let safeHost = Self.sanitizeHostKey(hostKey)
      let dir = thumbnailsDirectory(safeHost: safeHost)
      let fileURL = dir.appendingPathComponent("\(windowID).jpg")
      diskQueue.async { [weak self] in
        guard let self else { return }
        self.ensureThumbDirectoryOnDiskQueue(dir, safeHost: safeHost)
        try? jpeg.write(to: fileURL, options: .atomic)
      }
    }
    // Pre-decode off MainActor immediately on receipt so opening the App Library hits warm UIImages
    // without visible card-by-card pop-in or blank flash. Keep any previous decoded frame alive
    // until the new image finishes decoding.
    Task.detached(priority: .userInitiated) { [weak self] in
      let decoded = await self?.predecodeWindowThumbnail(
        data: jpeg,
        for: windowID,
        generation: generation,
        maxPixelSize: 360
      )
      if decoded != nil {
        onDecoded?()
      }
    }
  }

  public func cachedWindowThumbnail(for windowID: UInt32) -> UIImage? {
    let blocked: Bool = lock.withLock {
      if rejectedThumbnailIDs.contains(windowID) { return true }
      #if DEBUG
      if debugForceRejectAllThumbnails || debugForcedRejectedThumbnailIDs.contains(windowID) { return true }
      #endif
      return false
    }
    guard !blocked else { return nil }
    return decodedThumbnails.object(forKey: NSNumber(value: windowID))
  }

  /// Returns an already-decoded cached thumbnail, or synchronously decodes raw JPEG bytes if present
  /// (used for single-card interactive launch transitions when background pre-decode is still in flight).
  public func cachedOrImmediateWindowThumbnail(for windowID: UInt32, maxPixelSize: Int = 360) -> UIImage? {
    if let cached = cachedWindowThumbnail(for: windowID) {
      return cached
    }
    let snapshot: (data: Data, generation: UInt64)? = lock.withLock {
      if rejectedThumbnailIDs.contains(windowID) { return nil }
      #if DEBUG
      if debugForceRejectAllThumbnails || debugForcedRejectedThumbnailIDs.contains(windowID) { return nil }
      #endif
      guard let data = windowThumbnails[windowID], !data.isEmpty else { return nil }
      let generation = thumbnailDecodeGenerations[windowID] ?? 0
      return (data, generation)
    }
    guard let snapshot,
          let decoded = Self.decodeImage(data: snapshot.data, maxPixelSize: maxPixelSize)
    else {
      return nil
    }
    if Self.isDegenerateBlankThumbnail(decoded) {
      lock.withLock {
        if thumbnailDecodeGenerations[windowID] == snapshot.generation {
          rejectedThumbnailIDs.insert(windowID)
        }
      }
      decodedThumbnails.removeObject(forKey: NSNumber(value: windowID))
      return nil
    }
    let stillValid: Bool = lock.withLock {
      thumbnailDecodeGenerations[windowID] == snapshot.generation && !rejectedThumbnailIDs.contains(windowID)
    }
    if stillValid {
      decodedThumbnails.setObject(decoded, forKey: NSNumber(value: windowID), cost: Self.pixelCost(for: decoded))
    }
    return decoded
  }

  public func loadOrAwaitWindowThumbnail(
    for windowID: UInt32,
    hostKey: String? = nil,
    maxPixelSize: Int = 360
  ) async -> UIImage? {
    let blocked: Bool = lock.withLock {
      if rejectedThumbnailIDs.contains(windowID) { return true }
      #if DEBUG
      if debugForceRejectAllThumbnails || debugForcedRejectedThumbnailIDs.contains(windowID) { return true }
      #endif
      return false
    }
    guard !blocked else { return nil }

    if let cached = decodedThumbnails.object(forKey: NSNumber(value: windowID)) {
      return cached
    }
    let data: Data?
    if let existing = lock.withLock({ windowThumbnails[windowID] }) {
      data = existing
    } else if let hostKey, !hostKey.isEmpty,
              let diskData = await loadDiskWindowThumbnail(safeHost: Self.sanitizeHostKey(hostKey), windowID: windowID)
    {
      lock.withLock {
        if windowThumbnails[windowID] == nil {
          windowThumbnails[windowID] = diskData
        }
      }
      data = diskData
    } else {
      data = await waitForThumbnailData(windowID: windowID)
    }
    guard let data, !data.isEmpty, !Task.isCancelled else { return nil }
    let generation = lock.withLock { thumbnailDecodeGenerations[windowID] ?? 0 }

    return await decodeAndCacheThumbnail(
      data: data,
      for: windowID,
      generation: generation,
      maxPixelSize: maxPixelSize
    )
  }

  private func predecodeWindowThumbnail(
    data: Data,
    for windowID: UInt32,
    generation: UInt64,
    maxPixelSize: Int
  ) async -> UIImage? {
    let shouldDecode: Bool = lock.withLock {
      thumbnailDecodeGenerations[windowID] == generation && !rejectedThumbnailIDs.contains(windowID)
    }
    guard shouldDecode, !Task.isCancelled else { return nil }
    return await decodeAndCacheThumbnail(
      data: data,
      for: windowID,
      generation: generation,
      maxPixelSize: maxPixelSize
    )
  }

  private func decodeAndCacheThumbnail(
    data: Data,
    for windowID: UInt32,
    generation: UInt64,
    maxPixelSize: Int
  ) async -> UIImage? {
    await decodeGate.acquire()
    let stillCurrentBeforeDecode: Bool = lock.withLock {
      thumbnailDecodeGenerations[windowID] == generation && !rejectedThumbnailIDs.contains(windowID)
    }
    if Task.isCancelled || !stillCurrentBeforeDecode {
      await decodeGate.release()
      return nil
    }
    let decoded = await Task.detached(priority: .userInitiated) {
      Self.decodeImage(data: data, maxPixelSize: maxPixelSize)
    }.value
    await decodeGate.release()

    guard let decoded, !Task.isCancelled else { return nil }
    if Self.isDegenerateBlankThumbnail(decoded) {
      let matchesGeneration: Bool = lock.withLock {
        guard thumbnailDecodeGenerations[windowID] == generation else { return false }
        rejectedThumbnailIDs.insert(windowID)
        return true
      }
      if matchesGeneration {
        decodedThumbnails.removeObject(forKey: NSNumber(value: windowID))
      }
      return nil
    }
    let stillValid: Bool = lock.withLock {
      thumbnailDecodeGenerations[windowID] == generation && !rejectedThumbnailIDs.contains(windowID)
    }
    if stillValid {
      decodedThumbnails.setObject(decoded, forKey: NSNumber(value: windowID), cost: Self.pixelCost(for: decoded))
      return decoded
    }
    return decodedThumbnails.object(forKey: NSNumber(value: windowID))
  }

  public func removeWindowThumbnail(for windowID: UInt32) {
    let waitersToCancel: [CheckedContinuation<Data?, Never>] = lock.withLock {
      windowThumbnails.removeValue(forKey: windowID)
      thumbnailDecodeGenerations[windowID] = (thumbnailDecodeGenerations[windowID] ?? 0) &+ 1
      rejectedThumbnailIDs.remove(windowID)
      guard let waiters = thumbWaiters.removeValue(forKey: windowID) else { return [] }
      return Array(waiters.values)
    }
    for continuation in waitersToCancel {
      continuation.resume(returning: nil)
    }
    decodedThumbnails.removeObject(forKey: NSNumber(value: windowID))
  }

  public func pruneMemoryWindowThumbnails(keeping windowIDs: Set<UInt32>) {
    let staleIDs: [UInt32] = lock.withLock {
      let keys = windowThumbnails.keys.filter { !windowIDs.contains($0) }
      for id in keys {
        windowThumbnails.removeValue(forKey: id)
        thumbnailDecodeGenerations.removeValue(forKey: id)
        rejectedThumbnailIDs.remove(id)
      }
      return Array(keys)
    }
    for id in staleIDs {
      decodedThumbnails.removeObject(forKey: NSNumber(value: id))
    }
  }

  public func pruneDiskWindowThumbnails(keeping windowIDs: Set<UInt32>, for hostKey: String) {
    guard !hostKey.isEmpty else { return }
    let safeHost = Self.sanitizeHostKey(hostKey)
    let dir = thumbnailsDirectory(safeHost: safeHost)
    diskQueue.async {
      guard let files = try? FileManager.default.contentsOfDirectory(
        at: dir,
        includingPropertiesForKeys: nil,
        options: .skipsHiddenFiles
      ) else { return }
      for url in files where url.pathExtension.lowercased() == "jpg" {
        let stem = url.deletingPathExtension().lastPathComponent
        if let id = UInt32(stem), !windowIDs.contains(id) {
          try? FileManager.default.removeItem(at: url)
        }
      }
    }
  }

  public func clearWindowThumbnails() {
    let waitersToCancel: [CheckedContinuation<Data?, Never>] = lock.withLock {
      windowThumbnails.removeAll()
      thumbnailDecodeGenerations.removeAll()
      rejectedThumbnailIDs.removeAll()
      let all = thumbWaiters.values.flatMap(\.values)
      thumbWaiters.removeAll()
      return all
    }
    for continuation in waitersToCancel {
      continuation.resume(returning: nil)
    }
    decodedThumbnails.removeAllObjects()
  }

  #if DEBUG
  public func forceRejectThumbnailsForTesting(_ ids: Set<UInt32>?) {
    lock.withLock {
      if let ids {
        debugForceRejectAllThumbnails = false
        debugForcedRejectedThumbnailIDs = ids
      } else {
        debugForceRejectAllThumbnails = true
        debugForcedRejectedThumbnailIDs.removeAll()
      }
    }
    if let ids {
      for id in ids {
        decodedThumbnails.removeObject(forKey: NSNumber(value: id))
      }
    } else {
      decodedThumbnails.removeAllObjects()
    }
  }

  public func clearForcedThumbnailRejectionsForTesting() {
    lock.withLock {
      debugForceRejectAllThumbnails = false
      debugForcedRejectedThumbnailIDs.removeAll()
    }
  }
  #endif

  /// Detects degenerate all-white or near-uniform blank window captures from `CGSHWCaptureWindowList`
  /// so the UI renders a dark frosted glass placeholder instead of a glaring white block.
  /// Samples a `24×24` grid and inspects only the central `16×16` interior (`4..<20`) so transparent
  /// macOS rounded window corners and perimeter shadows never inflate luminance variance.
  public static func isDegenerateBlankThumbnail(_ image: UIImage) -> Bool {
    guard let cgImage = image.cgImage else { return false }
    let sampleSide = 24
    let bufferCount = sampleSide * sampleSide * 4
    var buffer = [UInt8](repeating: 0, count: bufferCount)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    guard let ctx = CGContext(
      data: &buffer,
      width: sampleSide,
      height: sampleSide,
      bitsPerComponent: 8,
      bytesPerRow: sampleSide * 4,
      space: colorSpace,
      bitmapInfo: bitmapInfo
    ) else {
      return false
    }
    ctx.interpolationQuality = .low
    ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleSide, height: sampleSide))

    var sumLum: Double = 0
    var sumSqLum: Double = 0
    var nearWhiteCount = 0
    var opaqueCount = 0

    for y in 4..<20 {
      for x in 4..<20 {
        let off = (y * sampleSide + x) * 4
        let alpha = buffer[off + 3]
        guard alpha >= 16 else { continue }
        let r = Double(buffer[off])
        let g = Double(buffer[off + 1])
        let b = Double(buffer[off + 2])
        let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
        sumLum += lum
        sumSqLum += lum * lum
        opaqueCount += 1
        if r >= 242 && g >= 242 && b >= 242 {
          nearWhiteCount += 1
        }
      }
    }

    guard opaqueCount > 0 else { return true }
    let n = Double(opaqueCount)
    let mean = sumLum / n
    let variance = max(0, (sumSqLum / n) - mean * mean)
    let stdDev = sqrt(variance)
    let whiteRatio = Double(nearWhiteCount) / n

    return (whiteRatio >= 0.95 && stdDev < 12.0) || (mean > 246.0 && stdDev < 6.0)
  }

  public func clearMemoryCache() {
    let waitersToCancel: [CheckedContinuation<Data?, Never>] = lock.withLock {
      rawPNGs.removeAll()
      let all = iconWaiters.values.flatMap(\.values)
      iconWaiters.removeAll()
      return all
    }
    for continuation in waitersToCancel {
      continuation.resume(returning: nil)
    }
    decodedIcons.removeAllObjects()
    clearWindowThumbnails()
  }

  /// Synchronously flushes pending disk index writes (primarily for deterministic unit test verification).
  public func flushDiskWrites() {
    diskQueue.sync {
      pendingIndexWorkItem?.cancel()
      pendingIndexWorkItem = nil
      flushPendingIndexWritesOnDiskQueue()
    }
  }

  // MARK: - Private Helpers

  private func waitForIconData(key: String) async -> Data? {
    let waiterID = UUID()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        enum Action {
          case resume(Data?)
          case parked
        }
        let action: Action = lock.withLock {
          if let existing = rawPNGs[key] {
            return .resume(existing)
          }
          if Task.isCancelled {
            return .resume(nil)
          }
          iconWaiters[key, default: [:]][waiterID] = continuation
          return .parked
        }
        if case .resume(let data) = action {
          continuation.resume(returning: data)
        }
      }
    } onCancel: {
      let removed: CheckedContinuation<Data?, Never>? = lock.withLock {
        guard var group = iconWaiters[key] else { return nil }
        let cont = group.removeValue(forKey: waiterID)
        if group.isEmpty {
          iconWaiters.removeValue(forKey: key)
        } else {
          iconWaiters[key] = group
        }
        return cont
      }
      removed?.resume(returning: nil)
    }
  }

  private func waitForThumbnailData(windowID: UInt32) async -> Data? {
    let waiterID = UUID()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        enum Action {
          case resume(Data?)
          case parked
        }
        let action: Action = lock.withLock {
          if let existing = windowThumbnails[windowID] {
            return .resume(existing)
          }
          if Task.isCancelled {
            return .resume(nil)
          }
          thumbWaiters[windowID, default: [:]][waiterID] = continuation
          return .parked
        }
        if case .resume(let data) = action {
          continuation.resume(returning: data)
        }
      }
    } onCancel: {
      let removed: CheckedContinuation<Data?, Never>? = lock.withLock {
        guard var group = thumbWaiters[windowID] else { return nil }
        let cont = group.removeValue(forKey: waiterID)
        if group.isEmpty {
          thumbWaiters.removeValue(forKey: windowID)
        } else {
          thumbWaiters[windowID] = group
        }
        return cont
      }
      removed?.resume(returning: nil)
    }
  }

  private func loadDiskWindowThumbnail(safeHost: String, windowID: UInt32) async -> Data? {
    let fileURL = thumbnailsDirectory(safeHost: safeHost).appendingPathComponent("\(windowID).jpg")
    return await Task.detached(priority: .userInitiated) {
      try? Data(contentsOf: fileURL)
    }.value
  }

  private func loadDiskPNG(safeHost: String, path: String) async -> Data? {
    let fileURL = hostDirectory(safeHost: safeHost).appendingPathComponent(Self.iconFileName(forPath: path))
    return await Task.detached(priority: .userInitiated) {
      try? Data(contentsOf: fileURL)
    }.value
  }

  private func loadIndexLockedIfNeeded(safeHost: String) {
    guard !loadedHosts.contains(safeHost) else { return }
    loadedHosts.insert(safeHost)
    let indexURL = hostDirectory(safeHost: safeHost).appendingPathComponent("index.json")
    if let data = try? Data(contentsOf: indexURL),
       let decoded = try? JSONDecoder().decode([String: String].self, from: data)
    {
      diskIndexByHost[safeHost] = decoded
    }
  }

  private func ensureDirectoryOnDiskQueue(_ dir: URL, safeHost: String) {
    guard !createdHostDirectories.contains(safeHost) else { return }
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    createdHostDirectories.insert(safeHost)
  }

  private func ensureThumbDirectoryOnDiskQueue(_ dir: URL, safeHost: String) {
    guard !createdThumbDirectories.contains(safeHost) else { return }
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    createdThumbDirectories.insert(safeHost)
  }

  private func scheduleIndexFlushOnDiskQueue(safeHost: String) {
    pendingIndexFlushHosts.insert(safeHost)
    pendingIndexWorkItem?.cancel()
    let work = DispatchWorkItem { [weak self] in
      self?.flushPendingIndexWritesOnDiskQueue()
    }
    pendingIndexWorkItem = work
    diskQueue.asyncAfter(deadline: .now() + .milliseconds(120), execute: work)
  }

  private func flushPendingIndexWritesOnDiskQueue() {
    let hosts = pendingIndexFlushHosts
    pendingIndexFlushHosts.removeAll()
    for safeHost in hosts {
      let snapshot: [String: String]? = lock.withLock {
        diskIndexByHost[safeHost]
      }
      guard let snapshot else { continue }
      let dir = hostDirectory(safeHost: safeHost)
      ensureDirectoryOnDiskQueue(dir, safeHost: safeHost)
      let indexURL = dir.appendingPathComponent("index.json")
      if let data = try? JSONEncoder().encode(snapshot) {
        try? data.write(to: indexURL, options: .atomic)
      }
    }
  }

  private func hostDirectory(safeHost: String) -> URL {
    cacheDirectory.appendingPathComponent(safeHost, isDirectory: true)
  }

  private func thumbnailsDirectory(safeHost: String) -> URL {
    hostDirectory(safeHost: safeHost).appendingPathComponent("thumbs", isDirectory: true)
  }

  private static func sanitizeHostKey(_ hostKey: String) -> String {
    let filtered = hostKey.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    return filtered.isEmpty ? "default" : filtered
  }

  private static func cacheKey(safeHost: String, path: String) -> String {
    "\(safeHost)|\(path)"
  }

  private static func iconFileName(forPath path: String) -> String {
    let digest = SHA256.hash(data: Data(path.utf8))
    let hex = digest.map { String(format: "%02x", $0) }.joined()
    return "\(hex).png"
  }

  private static func decodeImage(data: Data, maxPixelSize: Int) -> UIImage? {
    let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
    guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
      return UIImage(data: data)
    }
    let thumbOptions: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
    ]
    if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
      return UIImage(cgImage: cgImage)
    }
    return UIImage(data: data)
  }

  private static func pixelCost(for image: UIImage) -> Int {
    if let cg = image.cgImage {
      return max(1, cg.bytesPerRow * cg.height)
    }
    let w = Int(image.size.width * image.scale)
    let h = Int(image.size.height * image.scale)
    return max(1, w * h * 4)
  }
}
