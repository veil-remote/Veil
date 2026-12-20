import CoreGraphics
import Foundation
import ImageIO
import PinnaceProtocol
import UIKit

public enum EndpointInputParser {
  /// Parses a user-entered or pasted endpoint string (`192.168.1.20:5988`, `[fe80::1]:5990`, `mac.local`, etc.)
  /// into normalized `(host, portString)`. Returns empty portString if no valid explicit port is present.
  public static func splitHostAndPort(_ raw: String) -> (host: String, port: String) {
    var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return ("", "") }

    // Strip accidental URL scheme or trailing path if pasted from a browser/terminal.
    if let schemeRange = trimmed.range(of: "://") {
      trimmed = String(trimmed[schemeRange.upperBound...])
    }
    if let slashIdx = trimmed.firstIndex(of: "/") {
      trimmed = String(trimmed[..<slashIdx])
    }
    trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return ("", "") }

    // Bracketed IPv6: [fe80::1]:5988 or [fe80::1]
    if trimmed.hasPrefix("["), let closing = trimmed.firstIndex(of: "]") {
      let hostPart = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closing])
      let rest = String(trimmed[trimmed.index(after: closing)...])
      if rest.hasPrefix(":") {
        let candidatePort = String(rest.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsedPort = UInt16(candidatePort), parsedPort > 0 {
          return (hostPart, "\(parsedPort)")
        }
      }
      return (hostPart, "")
    }

    // Single colon `host:port` (avoid splitting bare IPv6 with multiple colons).
    let colonCount = trimmed.count(where: { $0 == ":" })
    if colonCount == 1, let colon = trimmed.firstIndex(of: ":") {
      let hostPart = String(trimmed[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines)
      let portPart = String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
      if !hostPart.isEmpty {
        if portPart.isEmpty {
          return (hostPart, "")
        }
        if let parsedPort = UInt16(portPart), parsedPort > 0 {
          return (hostPart, "\(parsedPort)")
        }
      }
    }

    return (trimmed, "")
  }

  public static func parseEndpoint(_ raw: String, defaultPort: UInt16 = Relay.defaultPort) -> HostEndpoint? {
    let (host, portStr) = splitHostAndPort(raw)
    guard !host.isEmpty else { return nil }
    let port = UInt16(portStr) ?? defaultPort
    return HostEndpoint(host: host, port: port)
  }
}

public struct HostEndpoint: Codable, Hashable, Sendable, Identifiable {
  public var host: String
  public var port: UInt16

  public var id: String { "\(host):\(port)" }

  public init(host: String, port: UInt16 = Relay.defaultPort) {
    self.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
    self.port = port
  }

  public var displayString: String {
    port == Relay.defaultPort ? host : "\(host):\(port)"
  }
}

public struct TrustedHost: Codable, Identifiable, Hashable, Sendable {
  public var hostKey: String
  public var name: String
  public var customName: String?
  public var addresses: [HostEndpoint]
  public var platform: Int
  public var lastConnectedAt: Date
  public var interactionMode: InteractionMode?
  public var isPinned: Bool
  public var macAddress: String?
  public var broadcastSubnet: String?
  public var autoReconnectAfterReboot: Bool?
  public var lastWakeSentAt: Date?
  public var islandSlotCount: IslandShortcutSlotCount?
  public var islandTopSlot: IslandShortcutAction?
  public var islandBottomSlot: IslandShortcutAction?
  public var islandTopOuterSlot: IslandShortcutAction?
  public var islandBottomOuterSlot: IslandShortcutAction?
  public var qualitySettings: HostQualitySettings?

  public var id: String { hostKey }

  enum CodingKeys: String, CodingKey {
    case hostKey
    case name
    case customName
    case addresses
    case platform
    case lastConnectedAt
    case interactionMode
    case isPinned
    case macAddress
    case broadcastSubnet
    case autoReconnectAfterReboot
    case lastWakeSentAt
    case islandSlotCount
    case islandTopSlot
    case islandBottomSlot
    case islandTopOuterSlot
    case islandBottomOuterSlot
    case qualitySettings
  }

  public init(
    hostKey: String,
    name: String,
    customName: String? = nil,
    addresses: [HostEndpoint],
    platform: Int = 0,
    lastConnectedAt: Date = .now,
    interactionMode: InteractionMode? = nil,
    isPinned: Bool = false,
    macAddress: String? = nil,
    broadcastSubnet: String? = nil,
    autoReconnectAfterReboot: Bool? = nil,
    lastWakeSentAt: Date? = nil,
    islandSlotCount: IslandShortcutSlotCount? = nil,
    islandTopSlot: IslandShortcutAction? = nil,
    islandBottomSlot: IslandShortcutAction? = nil,
    islandTopOuterSlot: IslandShortcutAction? = nil,
    islandBottomOuterSlot: IslandShortcutAction? = nil,
    qualitySettings: HostQualitySettings? = nil
  ) {
    self.hostKey = hostKey
    self.name = name
    self.customName = customName
    self.addresses = addresses
    self.platform = platform
    self.lastConnectedAt = lastConnectedAt
    self.interactionMode = interactionMode
    self.isPinned = isPinned
    self.macAddress = macAddress
    self.broadcastSubnet = broadcastSubnet
    self.autoReconnectAfterReboot = autoReconnectAfterReboot
    self.lastWakeSentAt = lastWakeSentAt
    self.islandSlotCount = islandSlotCount
    self.islandTopSlot = islandTopSlot
    self.islandBottomSlot = islandBottomSlot
    self.islandTopOuterSlot = islandTopOuterSlot
    self.islandBottomOuterSlot = islandBottomOuterSlot
    self.qualitySettings = qualitySettings
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.hostKey = try container.decode(String.self, forKey: .hostKey)
    self.name = try container.decode(String.self, forKey: .name)
    self.customName = try container.decodeIfPresent(String.self, forKey: .customName)
    self.addresses = try container.decode([HostEndpoint].self, forKey: .addresses)
    self.platform = try container.decode(Int.self, forKey: .platform)
    self.lastConnectedAt = try container.decode(Date.self, forKey: .lastConnectedAt)
    self.interactionMode = try container.decodeIfPresent(InteractionMode.self, forKey: .interactionMode)
    self.isPinned = try container.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
    self.macAddress = try container.decodeIfPresent(String.self, forKey: .macAddress)
    self.broadcastSubnet = try container.decodeIfPresent(String.self, forKey: .broadcastSubnet)
    self.autoReconnectAfterReboot = try container.decodeIfPresent(Bool.self, forKey: .autoReconnectAfterReboot)
    self.lastWakeSentAt = try container.decodeIfPresent(Date.self, forKey: .lastWakeSentAt)
    self.islandSlotCount = (try? container.decodeIfPresent(Int.self, forKey: .islandSlotCount))
      .flatMap(IslandShortcutSlotCount.init(rawValue:))
    self.islandTopSlot = try? container.decodeIfPresent(IslandShortcutAction.self, forKey: .islandTopSlot)
    self.islandBottomSlot = try? container.decodeIfPresent(IslandShortcutAction.self, forKey: .islandBottomSlot)
    self.islandTopOuterSlot = try? container.decodeIfPresent(IslandShortcutAction.self, forKey: .islandTopOuterSlot)
    self.islandBottomOuterSlot = try? container.decodeIfPresent(IslandShortcutAction.self, forKey: .islandBottomOuterSlot)
    self.qualitySettings = try container.decodeIfPresent(HostQualitySettings.self, forKey: .qualitySettings)
  }

  public var displayName: String {
    if let customName = customName?.trimmingCharacters(in: .whitespacesAndNewlines), !customName.isEmpty {
      return customName
    }
    return name
  }

  public var primaryAddressLabel: String {
    addresses.first?.displayString ?? "未知地址"
  }

  public var shortKey: String {
    String(hostKey.prefix(12))
  }

  public var normalizedMACAddress: String? {
    macAddress.flatMap(WakeOnLANService.normalizeMACAddress)
  }

  public var hasValidMACAddress: Bool {
    normalizedMACAddress != nil
  }

  public var isAutoReconnectAfterRebootEnabled: Bool {
    autoReconnectAfterReboot ?? true
  }

  public var hasCustomIslandShortcuts: Bool {
    islandSlotCount != nil
      || islandTopSlot != nil
      || islandBottomSlot != nil
      || islandTopOuterSlot != nil
      || islandBottomOuterSlot != nil
  }

  public var resolvedIslandShortcuts: HostIslandShortcuts {
    HostIslandShortcuts(
      slotCount: islandSlotCount ?? .two,
      topSlot: islandTopSlot ?? .copy,
      bottomSlot: islandBottomSlot ?? .paste,
      topOuterSlot: islandTopOuterSlot ?? HostIslandShortcuts.defaultTopOuterAction,
      bottomOuterSlot: islandBottomOuterSlot ?? HostIslandShortcuts.defaultBottomOuterAction
    )
  }

  public var resolvedQualitySettings: HostQualitySettings {
    qualitySettings ?? .default
  }
}

/// Persists paired/trusted Mac hosts (key + endpoints + metadata) in Keychain and caches 16:10 desktop thumbnails.
public final class TrustedHostStore: @unchecked Sendable {
  private let store: KeychainBlobStore
  private let previewDirectory: URL
  private let lock = NSLock()

  public init(
    service: String = "com.veil.client.trusted-hosts",
    account: String = "hosts-v1",
    fallbackDirectory: URL? = nil,
    previewDirectory: URL? = nil
  ) {
    self.store = KeychainBlobStore(
      service: service,
      account: account,
      fallbackFileName: "trusted-hosts.json",
      fallbackDirectory: fallbackDirectory
    )
    if let previewDirectory {
      self.previewDirectory = previewDirectory
    } else {
      let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        ?? FileManager.default.temporaryDirectory
      self.previewDirectory = caches.appendingPathComponent("VeilPreviews", isDirectory: true)
    }
  }

  public var backend: StorageBackend {
    store.load().backend
  }

  public func all() -> [TrustedHost] {
    lock.withLock {
      loadUnlocked().sorted { lhs, rhs in
        if lhs.isPinned != rhs.isPinned {
          return lhs.isPinned
        }
        return lhs.lastConnectedAt > rhs.lastConnectedAt
      }
    }
  }

  public func host(forKey hostKey: String) -> TrustedHost? {
    lock.withLock {
      loadUnlocked().first { $0.hostKey == hostKey }
    }
  }

  @discardableResult
  public func upsert(_ host: TrustedHost) throws -> StorageBackend {
    try lock.withLock {
      var list = loadUnlocked()
      if let idx = list.firstIndex(where: { $0.hostKey == host.hostKey }) {
        var merged = host
        if merged.customName == nil {
          merged.customName = list[idx].customName
        }
        if merged.interactionMode == nil {
          merged.interactionMode = list[idx].interactionMode
        }
        if !merged.isPinned {
          merged.isPinned = list[idx].isPinned
        }
        if merged.macAddress == nil {
          merged.macAddress = list[idx].macAddress
        }
        if merged.broadcastSubnet == nil {
          merged.broadcastSubnet = list[idx].broadcastSubnet
        }
        if merged.autoReconnectAfterReboot == nil {
          merged.autoReconnectAfterReboot = list[idx].autoReconnectAfterReboot
        }
        if merged.lastWakeSentAt == nil {
          merged.lastWakeSentAt = list[idx].lastWakeSentAt
        }
        if merged.islandSlotCount == nil {
          merged.islandSlotCount = list[idx].islandSlotCount
        }
        if merged.islandTopSlot == nil {
          merged.islandTopSlot = list[idx].islandTopSlot
        }
        if merged.islandBottomSlot == nil {
          merged.islandBottomSlot = list[idx].islandBottomSlot
        }
        if merged.islandTopOuterSlot == nil {
          merged.islandTopOuterSlot = list[idx].islandTopOuterSlot
        }
        if merged.islandBottomOuterSlot == nil {
          merged.islandBottomOuterSlot = list[idx].islandBottomOuterSlot
        }
        if merged.qualitySettings == nil {
          merged.qualitySettings = list[idx].qualitySettings
        }
        var seen = Set(merged.addresses)
        for existingEndpoint in list[idx].addresses where seen.insert(existingEndpoint).inserted {
          merged.addresses.append(existingEndpoint)
        }
        list[idx] = merged
      } else {
        list.append(host)
      }
      return try saveUnlocked(list)
    }
  }

  public func updateAddresses(hostKey: String, addresses: [HostEndpoint]) throws {
    try lock.withLock {
      var list = loadUnlocked()
      guard let idx = list.firstIndex(where: { $0.hostKey == hostKey }) else { return }
      list[idx].addresses = addresses
      _ = try saveUnlocked(list)
    }
  }

  public func rename(hostKey: String, customName: String?) throws {
    try lock.withLock {
      var list = loadUnlocked()
      guard let idx = list.firstIndex(where: { $0.hostKey == hostKey }) else { return }
      let trimmed = customName?.trimmingCharacters(in: .whitespacesAndNewlines)
      list[idx].customName = (trimmed?.isEmpty == false) ? trimmed : nil
      _ = try saveUnlocked(list)
    }
  }

  public func updateInteractionMode(hostKey: String, mode: InteractionMode?) throws {
    try lock.withLock {
      var list = loadUnlocked()
      guard let idx = list.firstIndex(where: { $0.hostKey == hostKey }) else { return }
      list[idx].interactionMode = mode
      _ = try saveUnlocked(list)
    }
  }

  public func setPinned(hostKey: String, isPinned: Bool) throws {
    try lock.withLock {
      var list = loadUnlocked()
      guard let idx = list.firstIndex(where: { $0.hostKey == hostKey }) else { return }
      list[idx].isPinned = isPinned
      _ = try saveUnlocked(list)
    }
  }

  public func updateRecoveryConfig(
    hostKey: String,
    macAddress: String?,
    broadcastSubnet: String?,
    autoReconnectAfterReboot: Bool
  ) throws {
    try lock.withLock {
      var list = loadUnlocked()
      guard let idx = list.firstIndex(where: { $0.hostKey == hostKey }) else { return }
      let cleanedMAC = macAddress?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      list[idx].macAddress = cleanedMAC.isEmpty ? nil : (WakeOnLANService.normalizeMACAddress(cleanedMAC) ?? cleanedMAC)
      let cleanedSubnet = broadcastSubnet?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      list[idx].broadcastSubnet = cleanedSubnet.isEmpty ? nil : cleanedSubnet
      list[idx].autoReconnectAfterReboot = autoReconnectAfterReboot
      _ = try saveUnlocked(list)
    }
  }

  public func recordWakeSent(hostKey: String, at date: Date = .now) throws {
    try lock.withLock {
      var list = loadUnlocked()
      guard let idx = list.firstIndex(where: { $0.hostKey == hostKey }) else { return }
      list[idx].lastWakeSentAt = date
      _ = try saveUnlocked(list)
    }
  }

  public func updateIslandShortcuts(hostKey: String, shortcuts: HostIslandShortcuts) throws {
    try lock.withLock {
      var list = loadUnlocked()
      guard let idx = list.firstIndex(where: { $0.hostKey == hostKey }) else { return }
      list[idx].islandSlotCount = shortcuts.slotCount
      list[idx].islandTopSlot = shortcuts.topSlot
      list[idx].islandBottomSlot = shortcuts.bottomSlot
      list[idx].islandTopOuterSlot = shortcuts.topOuterSlot
      list[idx].islandBottomOuterSlot = shortcuts.bottomOuterSlot
      _ = try saveUnlocked(list)
    }
  }

  public func updateQualitySettings(hostKey: String, quality: HostQualitySettings) throws {
    try lock.withLock {
      var list = loadUnlocked()
      guard let idx = list.firstIndex(where: { $0.hostKey == hostKey }) else { return }
      list[idx].qualitySettings = quality
      _ = try saveUnlocked(list)
    }
  }

  public func remove(hostKey: String) throws {
    try lock.withLock {
      var list = loadUnlocked()
      list.removeAll { $0.hostKey == hostKey }
      _ = try saveUnlocked(list)
    }
    deletePreview(for: hostKey)
  }

  /// Detects pure-black / sleep / privacy-screen preview images so they never overwrite valid thumbnails
  /// or render as broken black rectangles on the host list.
  public static func isBlankOrBlackPreview(_ image: UIImage) -> Bool {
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
    var maxLum: Double = 0
    var nearBlackCount = 0
    var opaqueCount = 0

    for y in 2..<22 {
      for x in 2..<22 {
        let off = (y * sampleSide + x) * 4
        let alpha = buffer[off + 3]
        guard alpha >= 16 else { continue }
        let r = Double(buffer[off])
        let g = Double(buffer[off + 1])
        let b = Double(buffer[off + 2])
        let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
        sumLum += lum
        sumSqLum += lum * lum
        maxLum = max(maxLum, lum)
        opaqueCount += 1
        if lum <= 14.0 {
          nearBlackCount += 1
        }
      }
    }

    guard opaqueCount > 0 else { return true }
    let n = Double(opaqueCount)
    let mean = sumLum / n
    let variance = max(0, (sumSqLum / n) - mean * mean)
    let stdDev = sqrt(variance)
    let nearBlackRatio = Double(nearBlackCount) / n

    return (nearBlackRatio >= 0.96 && stdDev < 10.0) || (mean < 9.0 && stdDev < 7.0 && maxLum < 38.0)
  }

  public static func isBlankOrBlackPreviewData(_ jpeg: Data) -> Bool {
    guard let cgImage = decodePreviewThumbnailCGImage(jpeg) else { return true }
    return isBlankOrBlackPreview(UIImage(cgImage: cgImage))
  }

  private static func decodePreviewThumbnailCGImage(_ data: Data) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 48,
    ]
    if let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
      return thumb
    }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
  }

  @discardableResult
  public func savePreview(_ jpeg: Data, for hostKey: String) -> Bool {
    guard !jpeg.isEmpty else { return false }
    if let cgImage = Self.decodePreviewThumbnailCGImage(jpeg) {
      if Self.isBlankOrBlackPreview(UIImage(cgImage: cgImage)) {
        return false
      }
    } else if jpeg.count > 16 {
      return false
    }
    try? FileManager.default.createDirectory(at: previewDirectory, withIntermediateDirectories: true)
    do {
      try jpeg.write(to: previewURL(for: hostKey), options: .atomic)
      return true
    } catch {
      return false
    }
  }

  public func loadPreview(for hostKey: String) -> Data? {
    try? Data(contentsOf: previewURL(for: hostKey))
  }

  public func deletePreview(for hostKey: String) {
    try? FileManager.default.removeItem(at: previewURL(for: hostKey))
  }

  private func previewURL(for hostKey: String) -> URL {
    let safeName = hostKey.filter { $0.isLetter || $0.isNumber }
    return previewDirectory.appendingPathComponent("\(safeName).jpg")
  }

  private func loadUnlocked() -> [TrustedHost] {
    guard let data = store.load().data else { return [] }
    return (try? JSONDecoder().decode([TrustedHost].self, from: data)) ?? []
  }

  private func saveUnlocked(_ list: [TrustedHost]) throws -> StorageBackend {
    let data = try JSONEncoder().encode(list)
    return try store.save(data)
  }
}
