import Foundation
import LocalAuthentication
import os
import Security

private let passwordStoreLog = Logger(subsystem: "com.veil.client", category: "PasswordStore")

public enum HostPasswordReadResult: Equatable, Sendable {
  case unlocked(String)
  case cancelled
  case failed(String?)
  case notFound
}

public enum HostBiometryKind: Equatable, Sendable {
  case faceID
  case touchID
  case opticID
  case passcodeOnly

  public var displayName: String {
    switch self {
    case .faceID: "面容 ID"
    case .touchID: "触控 ID"
    case .opticID: "视控 ID"
    case .passcodeOnly: "设备密码"
    }
  }

  public var symbolName: String {
    switch self {
    case .faceID: "faceid"
    case .touchID: "touchid"
    case .opticID: "opticid"
    case .passcodeOnly: "lock.shield"
    }
  }
}

/// Persists each paired Mac's login password in iOS Keychain protected by biometrics/passcode (`SecAccessControl`),
/// keyed by `hostKey`. Falls back to an app-private file only when unsigned simulator builds lack Keychain
/// entitlements (`errSecMissingEntitlement`).
public final class HostPasswordStore: @unchecked Sendable {
  public static let shared = HostPasswordStore()

  private static let biometricEnabledDefaultsKey = "veil.hostPassword.biometricEnabledByHostKey"

  public let service: String
  private let fallbackDirectory: URL?
  private let fallbackFileName: String
  private let defaults: UserDefaults
  private let lock = NSLock()

  public init(
    service: String = "com.veil.client.host-password",
    fallbackFileName: String = "host-passwords.json",
    fallbackDirectory: URL? = nil,
    defaults: UserDefaults = .standard
  ) {
    self.service = service
    self.fallbackFileName = fallbackFileName
    self.fallbackDirectory = fallbackDirectory
    self.defaults = defaults
  }

  public var biometryKind: HostBiometryKind {
    let context = LAContext()
    var error: NSError?
    _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    switch context.biometryType {
    case .faceID:
      return .faceID
    case .touchID:
      return .touchID
    case .opticID:
      return .opticID
    case .none:
      return .passcodeOnly
    @unknown default:
      return .passcodeOnly
    }
  }

  public func isBiometricUnlockEnabled(for hostKey: String) -> Bool {
    guard !hostKey.isEmpty else { return false }
    return lock.withLock {
      let map = defaults.dictionary(forKey: Self.biometricEnabledDefaultsKey) as? [String: Bool]
      return map?[hostKey] ?? true
    }
  }

  public func setBiometricUnlockEnabled(_ enabled: Bool, for hostKey: String) {
    guard !hostKey.isEmpty else { return }
    lock.withLock {
      var map = (defaults.dictionary(forKey: Self.biometricEnabledDefaultsKey) as? [String: Bool]) ?? [:]
      map[hostKey] = enabled
      defaults.set(map, forKey: Self.biometricEnabledDefaultsKey)
    }
  }

  public func clearBiometricUnlockPreference(for hostKey: String) {
    guard !hostKey.isEmpty else { return }
    lock.withLock {
      guard var map = defaults.dictionary(forKey: Self.biometricEnabledDefaultsKey) as? [String: Bool],
            map.removeValue(forKey: hostKey) != nil
      else { return }
      if map.isEmpty {
        defaults.removeObject(forKey: Self.biometricEnabledDefaultsKey)
      } else {
        defaults.set(map, forKey: Self.biometricEnabledDefaultsKey)
      }
    }
  }

  /// Checks whether a password exists for `hostKey` WITHOUT ever triggering Face ID / Touch ID UI.
  public func hasSavedPassword(for hostKey: String) -> Bool {
    guard !hostKey.isEmpty else { return false }
    let context = LAContext()
    context.interactionNotAllowed = true

    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: hostKey,
      kSecReturnAttributes: true,
      kSecMatchLimit: kSecMatchLimitOne,
      kSecUseAuthenticationContext: context,
    ]
    var item: CFTypeRef?
    let status = lock.withLock {
      SecItemCopyMatching(query as CFDictionary, &item)
    }
    switch status {
    case errSecSuccess, errSecInteractionNotAllowed, errSecAuthFailed:
      passwordStoreLog.notice("hasSavedPassword hostPrefix=\(String(hostKey.prefix(8)), privacy: .public) status=\(status) -> true")
      return true
    case errSecMissingEntitlement, errSecNotAvailable, errSecItemNotFound:
      let hasFallback = lock.withLock {
        !(loadFallbackMapUnlocked()[hostKey]?.isEmpty ?? true)
      }
      passwordStoreLog.notice("hasSavedPassword hostPrefix=\(String(hostKey.prefix(8)), privacy: .public) status=\(status) fallback=\(hasFallback)")
      return hasFallback
    default:
      let hasFallback = lock.withLock {
        !(loadFallbackMapUnlocked()[hostKey]?.isEmpty ?? true)
      }
      passwordStoreLog.warning("hasSavedPassword hostPrefix=\(String(hostKey.prefix(8)), privacy: .public) unexpectedStatus=\(status) fallback=\(hasFallback)")
      return hasFallback
    }
  }

  @discardableResult
  public func savePassword(_ password: String, for hostKey: String) throws -> StorageBackend {
    guard !hostKey.isEmpty, !password.isEmpty, let data = password.data(using: .utf8) else {
      throw KeychainStoreError.unhandledOSStatus(errSecParam)
    }

    let authCheckContext = LAContext()
    let hasBiometrics = authCheckContext.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    let hasPasscode = authCheckContext.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)

    var accessControl: SecAccessControl?
    if hasBiometrics || hasPasscode {
      var cfError: Unmanaged<CFError>?
      accessControl = SecAccessControlCreateWithFlags(
        nil,
        kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        .userPresence,
        &cfError
      )
    }

    let baseQuery: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: hostKey,
    ]

    var addItem = baseQuery
    addItem[kSecValueData] = data
    if let accessControl {
      addItem[kSecAttrAccessControl] = accessControl
    } else {
      addItem[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    }

    let status: OSStatus = lock.withLock {
      SecItemDelete(baseQuery as CFDictionary)
      var currentStatus = SecItemAdd(addItem as CFDictionary, nil)
      if currentStatus == errSecDuplicateItem {
        SecItemDelete(baseQuery as CFDictionary)
        currentStatus = SecItemAdd(addItem as CFDictionary, nil)
      }
      if (currentStatus == errSecParam || currentStatus == errSecAuthFailed), accessControl != nil {
        var plainItem = baseQuery
        plainItem[kSecValueData] = data
        plainItem[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemDelete(baseQuery as CFDictionary)
        currentStatus = SecItemAdd(plainItem as CFDictionary, nil)
      }

      if currentStatus == errSecSuccess {
        var map = loadFallbackMapUnlocked()
        if map.removeValue(forKey: hostKey) != nil {
          try? saveFallbackMapUnlocked(map)
        }
      }
      return currentStatus
    }

    if status == errSecSuccess {
      passwordStoreLog.notice("savePassword hostPrefix=\(String(hostKey.prefix(8)), privacy: .public) backend=keychain hasACL=\(accessControl != nil)")
      return .keychain
    }
    if status == errSecMissingEntitlement || status == errSecNotAvailable {
      try saveFallbackEntry(password, for: hostKey)
      passwordStoreLog.notice("savePassword hostPrefix=\(String(hostKey.prefix(8)), privacy: .public) backend=simulatorFallback status=\(status)")
      return .simulatorFallback
    }
    passwordStoreLog.error("savePassword hostPrefix=\(String(hostKey.prefix(8)), privacy: .public) failed status=\(status)")
    throw KeychainStoreError.unhandledOSStatus(status)
  }

  /// Reads the saved password for `hostKey`, prompting Face ID / Touch ID / passcode via `LAContext`.
  public func loadPassword(for hostKey: String, reason: String) async -> HostPasswordReadResult {
    guard !hostKey.isEmpty else { return .notFound }

    let serviceSnapshot = service
    func attemptKeychainRead() async -> (status: OSStatus, password: String?) {
      await Task.detached(priority: .userInitiated) {
        let context = LAContext()
        context.localizedReason = reason
        let query: [CFString: Any] = [
          kSecClass: kSecClassGenericPassword,
          kSecAttrService: serviceSnapshot,
          kSecAttrAccount: hostKey,
          kSecReturnData: true,
          kSecMatchLimit: kSecMatchLimitOne,
          kSecUseAuthenticationContext: context,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess,
           let data = result as? Data,
           let decoded = String(data: data, encoding: .utf8),
           !decoded.isEmpty
        {
          return (status, decoded)
        }
        return (status, nil)
      }.value
    }

    var keychainAttempt = await attemptKeychainRead()
    if keychainAttempt.status == errSecInteractionNotAllowed {
      passwordStoreLog.notice("loadPassword hostPrefix=\(String(hostKey.prefix(8)), privacy: .public) hit errSecInteractionNotAllowed; retrying after 120ms")
      try? await Task.sleep(for: .milliseconds(120))
      if !Task.isCancelled {
        keychainAttempt = await attemptKeychainRead()
      }
    }

    passwordStoreLog.notice("loadPassword hostPrefix=\(String(hostKey.prefix(8)), privacy: .public) status=\(keychainAttempt.status)")

    switch keychainAttempt.status {
    case errSecSuccess:
      if let password = keychainAttempt.password {
        return .unlocked(password)
      }
      return .notFound

    case errSecUserCanceled:
      return .cancelled

    case errSecAuthFailed:
      return .failed(nil)

    case errSecMissingEntitlement, errSecNotAvailable, errSecItemNotFound:
      let fallbackPassword: String? = lock.withLock {
        let value = loadFallbackMapUnlocked()[hostKey]
        return (value?.isEmpty == false) ? value : nil
      }
      guard let fallbackPassword else {
        return .notFound
      }
      return await authenticateSimulatorFallback(password: fallbackPassword, reason: reason)

    default:
      return .failed(nil)
    }
  }

  public func deletePassword(for hostKey: String) {
    guard !hostKey.isEmpty else { return }
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: hostKey,
    ]
    lock.withLock {
      SecItemDelete(query as CFDictionary)
      var map = loadFallbackMapUnlocked()
      if map.removeValue(forKey: hostKey) != nil {
        try? saveFallbackMapUnlocked(map)
      }
    }
    passwordStoreLog.notice("deletePassword hostPrefix=\(String(hostKey.prefix(8)), privacy: .public)")
  }

  public func clearHostData(for hostKey: String) {
    deletePassword(for: hostKey)
    clearBiometricUnlockPreference(for: hostKey)
  }

  // MARK: - Simulator Fallback & Private Helpers

  private func authenticateSimulatorFallback(password: String, reason: String) async -> HostPasswordReadResult {
    let context = LAContext()
    var policyError: NSError?
    let policy: LAPolicy?
    if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &policyError) {
      policy = .deviceOwnerAuthenticationWithBiometrics
    } else if context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &policyError) {
      policy = .deviceOwnerAuthentication
    } else {
      policy = nil
    }

    guard let policy else {
      return .unlocked(password)
    }

    do {
      let verified = try await context.evaluatePolicy(policy, localizedReason: reason)
      return verified ? .unlocked(password) : .failed(nil)
    } catch let error as LAError {
      switch error.code {
      case .userCancel, .systemCancel, .appCancel:
        return .cancelled
      case .biometryNotAvailable, .biometryNotEnrolled, .passcodeNotSet:
        return .unlocked(password)
      default:
        return .failed(nil)
      }
    } catch {
      return .failed(nil)
    }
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

  private func loadFallbackMapUnlocked() -> [String: String] {
    guard let data = try? Data(contentsOf: resolvedFallbackURL()) else { return [:] }
    return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
  }

  private func saveFallbackMapUnlocked(_ map: [String: String]) throws {
    let url = resolvedFallbackURL()
    if map.isEmpty {
      try? FileManager.default.removeItem(at: url)
      return
    }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let data = try JSONEncoder().encode(map)
    try data.write(to: url, options: .atomic)
  }

  private func saveFallbackEntry(_ password: String, for hostKey: String) throws {
    try lock.withLock {
      var map = loadFallbackMapUnlocked()
      map[hostKey] = password
      try saveFallbackMapUnlocked(map)
    }
  }
}
