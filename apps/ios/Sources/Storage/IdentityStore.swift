import Foundation

public struct LoadedIdentity: Sendable {
  public let identity: TransportIdentity
  public let key: String
  public let backend: StorageBackend

  public var shortFingerprint: String {
    String(key.prefix(12))
  }
}

/// Loads or creates this client's persistent P-256 TLS identity in Keychain (with unsigned-simulator fallback).
public final class IdentityStore: Sendable {
  private struct PersistedIdentity: Codable {
    let certificate: Data
    let privateKey: Data
  }

  private let store: KeychainBlobStore

  public init(
    service: String = "com.veil.client.identity",
    account: String = "device-p256",
    fallbackDirectory: URL? = nil
  ) {
    self.store = KeychainBlobStore(
      service: service,
      account: account,
      fallbackFileName: "identity.json",
      fallbackDirectory: fallbackDirectory
    )
  }

  public func loadOrCreate() throws -> LoadedIdentity {
    let existing = store.load()
    if let data = existing.data,
       let decoded = try? JSONDecoder().decode(PersistedIdentity.self, from: data),
       let identity = try? TransportIdentity.fromDER(certificate: decoded.certificate, privateKey: decoded.privateKey)
    {
      return LoadedIdentity(identity: identity, key: identity.key, backend: existing.backend)
    }

    let fresh = try TransportIdentity.generate()
    let encoded = try JSONEncoder().encode(
      PersistedIdentity(certificate: fresh.certificate, privateKey: fresh.privateKey)
    )
    let backend = try store.save(encoded)
    return LoadedIdentity(identity: fresh, key: fresh.key, backend: backend)
  }

  public func reset() {
    store.delete()
  }
}
