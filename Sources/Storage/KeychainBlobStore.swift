import Foundation
import Security

public enum StorageBackend: String, Sendable, Equatable {
  case keychain
  case simulatorFallback

  public var displayName: String {
    switch self {
    case .keychain: "Keychain"
    case .simulatorFallback: "Simulator Fallback"
    }
  }
}

/// Persists sensitive blobs in iOS Keychain and falls back to an app-private file only when an unsigned simulator build
/// lacks Keychain entitlements (`errSecMissingEntitlement`).
public struct KeychainBlobStore: Sendable {
  public let service: String
  public let account: String
  private let fallbackDirectory: URL?
  private let fallbackFileName: String
  private let accessibleAfterFirstUnlock: Bool

  public init(
    service: String,
    account: String,
    fallbackFileName: String,
    fallbackDirectory: URL? = nil,
    accessibleAfterFirstUnlock: Bool = true
  ) {
    self.service = service
    self.account = account
    self.fallbackFileName = fallbackFileName
    self.fallbackDirectory = fallbackDirectory
    self.accessibleAfterFirstUnlock = accessibleAfterFirstUnlock
  }

  public func load() -> (data: Data?, backend: StorageBackend) {
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: account,
      kSecReturnData: true,
      kSecMatchLimit: kSecMatchLimitOne,
    ]
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    switch status {
    case errSecSuccess:
      return (result as? Data, .keychain)
    case errSecItemNotFound:
      if let fallbackData = try? Data(contentsOf: resolvedFallbackURL()) {
        return (fallbackData, .simulatorFallback)
      }
      return (nil, .keychain)
    case errSecMissingEntitlement, errSecNotAvailable:
      let fallbackData = try? Data(contentsOf: resolvedFallbackURL())
      return (fallbackData, .simulatorFallback)
    default:
      return (nil, .keychain)
    }
  }

  @discardableResult
  public func save(_ data: Data) throws -> StorageBackend {
    let baseQuery: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: account,
    ]
    let accessibility = accessibleAfterFirstUnlock
      ? kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      : kSecAttrAccessibleWhenUnlockedThisDeviceOnly

    var addItem = baseQuery
    addItem[kSecValueData] = data
    addItem[kSecAttrAccessible] = accessibility

    SecItemDelete(baseQuery as CFDictionary)
    let status = SecItemAdd(addItem as CFDictionary, nil)
    if status == errSecSuccess {
      try? FileManager.default.removeItem(at: resolvedFallbackURL())
      return .keychain
    }
    if status == errSecMissingEntitlement || status == errSecNotAvailable {
      let url = resolvedFallbackURL()
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: url, options: .atomic)
      return .simulatorFallback
    }
    throw KeychainStoreError.unhandledOSStatus(status)
  }

  public func delete() {
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: account,
    ]
    SecItemDelete(query as CFDictionary)
    try? FileManager.default.removeItem(at: resolvedFallbackURL())
  }

  private func resolvedFallbackURL() -> URL {
    if let fallbackDirectory {
      return fallbackDirectory.appendingPathComponent(fallbackFileName)
    }
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    return base.appendingPathComponent("Veil", isDirectory: true)
      .appendingPathComponent(fallbackFileName)
  }
}

public enum KeychainStoreError: Error, LocalizedError, Equatable {
  case unhandledOSStatus(OSStatus)

  public var errorDescription: String? {
    switch self {
    case .unhandledOSStatus(let status):
      "Keychain operation failed with status \(status)"
    }
  }
}
