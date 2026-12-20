import Foundation
import Network
import Observation
import PinnaceProtocol

public struct DiscoveredHost: Identifiable, Hashable, Sendable {
  public let id: String
  public let displayName: String
  public let hostKey: String?
  public let hostAddress: String
  public let port: UInt16

  public init(
    id: String,
    displayName: String,
    hostKey: String?,
    hostAddress: String,
    port: UInt16 = Relay.defaultPort
  ) {
    self.id = id
    self.displayName = displayName
    self.hostKey = hostKey
    self.hostAddress = hostAddress
    self.port = port
  }
}

/// Discovers Macs with an open pairing window via Bonjour `_pinnace._tcp` (`Protocol/v1.md` §10).
@MainActor
@Observable
public final class BonjourHostBrowser {
  public private(set) var hosts: [DiscoveredHost] = []
  public private(set) var isSearching = false
  public private(set) var lastError: String?

  private var browser: NWBrowser?

  public init() {}

  public func start() {
    guard browser == nil else { return }
    let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(type: Relay.bonjourType, domain: "local.")
    let parameters = NWParameters.tcp
    parameters.includePeerToPeer = true
    let browser = NWBrowser(for: descriptor, using: parameters)

    browser.stateUpdateHandler = { [weak self] state in
      Task { @MainActor [weak self] in
        guard let self else { return }
        switch state {
        case .ready:
          self.isSearching = true
          self.lastError = nil
        case .failed(let error):
          self.isSearching = false
          self.lastError = error.localizedDescription
        case .cancelled:
          self.isSearching = false
        default:
          break
        }
      }
    }

    browser.browseResultsChangedHandler = { [weak self] results, _ in
      let parsed: [DiscoveredHost] = results.compactMap { result in
        guard case .service(let name, _, _, _) = result.endpoint else { return nil }
        var hostKey: String?
        var txtHost: String?
        if case .bonjour(let txtRecord) = result.metadata {
          let dict = txtRecord.dictionary
          hostKey = dict[Relay.txtKey]
          txtHost = dict[Relay.txtHost]
        }
        let cleanedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidateAddress: String
        if let txtHost, !txtHost.isEmpty {
          candidateAddress = txtHost
        } else if !cleanedName.isEmpty {
          candidateAddress = cleanedName.hasSuffix(".local") ? cleanedName : "\(cleanedName).local"
        } else {
          return nil
        }
        let display = txtHost?.replacingOccurrences(of: ".local", with: "") ?? (cleanedName.isEmpty ? candidateAddress : cleanedName)
        let identifier = hostKey ?? "\(name)|\(candidateAddress)"
        return DiscoveredHost(
          id: identifier,
          displayName: display,
          hostKey: hostKey,
          hostAddress: candidateAddress,
          port: Relay.defaultPort
        )
      }
      .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }

      Task { @MainActor [weak self] in
        self?.hosts = parsed
      }
    }

    self.browser = browser
    isSearching = true
    browser.start(queue: DispatchQueue(label: "com.veil.client.bonjour", qos: .utility))
  }

  public func stop() {
    browser?.cancel()
    browser = nil
    isSearching = false
  }
}
