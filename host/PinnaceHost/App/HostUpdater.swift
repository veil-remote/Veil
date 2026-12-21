// Modified by Veil Contributors (forked from PinnaceHost v0.1.4, Apache-2.0).
import AppKit
import Foundation
import Observation
import OSLog
import PinnaceHostKit

private nonisolated let log = Logger.host("Updater")

/// Checks `veil-remote/Veil` GitHub Releases for the latest `host-v*` or unified `v*` (excluding legacy `v0.1.0`) macOS host release.
/// In-place download and bundle replacement are permanently disabled so updates never overwrite this build.
@Observable
final class HostUpdater {
  nonisolated struct Release: Equatable, Sendable {
    let version: String
    let tag: String
    let pageURL: URL
  }

  enum Phase: Equatable {
    case idle
    case checking
    case upToDate
    case available(Release)
    case failed(String)
  }

  nonisolated private struct GitHubReleasePayload: Decodable, Sendable {
    let tagName: String
    let htmlURL: String?
    let draft: Bool?
    let prerelease: Bool?

    enum CodingKeys: String, CodingKey {
      case tagName = "tag_name"
      case htmlURL = "html_url"
      case draft
      case prerelease
    }
  }

  nonisolated private struct ParsedVersion: Sendable {
    let core: [Int]
    let hasPrerelease: Bool
  }

  nonisolated static let hostTagPrefix = "host-v"
  nonisolated static let latestReleaseAPIURL = URL(string: "https://api.github.com/repos/veil-remote/Veil/releases?per_page=20")!
  nonisolated static let releasesPageURL = URL(string: "https://github.com/veil-remote/Veil/releases")!

  let currentVersion: String
  let latestReleaseURL: URL
  let canInstallInPlace = false
  private(set) var phase = Phase.idle

  @ObservationIgnored private var activeCheckTask: Task<Void, Never>?
  @ObservationIgnored private var checkGeneration: UInt64 = 0
  private let openURL: @MainActor (URL) -> Void
  private let fetchLatestHandler: (@Sendable (URL) async throws -> Release?)?
  private let upToDateResetDelay: Duration

  init(
    currentVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
    checkOnLaunch: Bool = false,
    upToDateResetDelay: Duration = .seconds(3),
    openURL: @MainActor @escaping (URL) -> Void = { NSWorkspace.shared.open($0) },
    fetchLatest: (@Sendable (URL) async throws -> Release?)? = nil
  ) {
    self.currentVersion = currentVersion
    self.latestReleaseURL = Self.latestReleaseAPIURL
    self.upToDateResetDelay = upToDateResetDelay
    self.openURL = openURL
    self.fetchLatestHandler = fetchLatest
    log.notice(
      "Updater configured: apiURL=\(self.latestReleaseURL.absoluteString, privacy: .public), releasesURL=\(Self.releasesPageURL.absoluteString, privacy: .public), currentVersion=\(self.currentVersion, privacy: .public), autoInstall=false, checkOnLaunch=\(checkOnLaunch, privacy: .public)"
    )
    if checkOnLaunch {
      activeCheckTask = Task { [weak self] in
        await self?.check(manual: false)
      }
    }
  }

  nonisolated static func isAllowedAPIURL(_ url: URL) -> Bool {
    guard url.scheme?.lowercased() == "https",
          url.host?.lowercased() == "api.github.com",
          url.path == "/repos/veil-remote/Veil/releases",
          url.query == "per_page=20",
          url.fragment == nil,
          url.user == nil,
          url.password == nil,
          url.port == nil
    else { return false }
    return true
  }

  nonisolated static func validatedReleasePageURL(_ raw: String?) -> URL? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
          let url = URL(string: trimmed),
          url.scheme?.lowercased() == "https",
          url.host?.lowercased() == "github.com",
          url.user == nil,
          url.password == nil,
          url.port == nil,
          !url.pathComponents.contains(".."),
          url.path == "/veil-remote/Veil/releases" || url.path.hasPrefix("/veil-remote/Veil/releases/")
    else { return nil }
    return url
  }

  nonisolated static func parseLatestRelease(from data: Data) -> Release? {
    guard let payloads = try? JSONDecoder().decode([GitHubReleasePayload].self, from: data) else {
      return nil
    }
    var best: Release?
    for payload in payloads {
      if payload.draft == true || payload.prerelease == true {
        continue
      }
      let tag = payload.tagName.trimmingCharacters(in: .whitespacesAndNewlines)
      let lowered = tag.lowercased()
      let version: String
      if tag.count > hostTagPrefix.count, lowered.hasPrefix(hostTagPrefix) {
        version = String(tag.dropFirst(hostTagPrefix.count))
      } else if tag.count > 1, lowered.hasPrefix("v"), lowered != "v0.1.0" {
        version = String(tag.dropFirst(1))
      } else {
        continue
      }
      guard let parsed = parseVersion(version), !parsed.hasPrerelease else { continue }
      let pageURL = validatedReleasePageURL(payload.htmlURL)
        ?? releasesPageURL.appending(path: "tag").appending(path: tag)
      let candidate = Release(version: version, tag: tag, pageURL: pageURL)
      if let currentBest = best {
        if isNewerVersion(candidate.version, than: currentBest.version) {
          best = candidate
        }
      } else {
        best = candidate
      }
    }
    return best
  }

  nonisolated static func isNewerVersion(_ candidate: String, than current: String) -> Bool {
    guard let candidateVersion = parseVersion(candidate),
          let currentVersion = parseVersion(current)
    else { return false }
    let count = max(candidateVersion.core.count, currentVersion.core.count)
    for index in 0..<count {
      let lhs = index < candidateVersion.core.count ? candidateVersion.core[index] : 0
      let rhs = index < currentVersion.core.count ? currentVersion.core[index] : 0
      if lhs != rhs {
        return lhs > rhs
      }
    }
    if candidateVersion.hasPrerelease {
      return false
    }
    return currentVersion.hasPrerelease
  }

  nonisolated private static func parseVersion(_ raw: String) -> ParsedVersion? {
    var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if value.prefix(hostTagPrefix.count).lowercased() == hostTagPrefix {
      value = String(value.dropFirst(hostTagPrefix.count))
    } else if value.hasPrefix("v") || value.hasPrefix("V") {
      value.removeFirst()
    }
    guard !value.isEmpty else { return nil }
    if let plusIndex = value.firstIndex(of: "+") {
      value = String(value[..<plusIndex])
    }
    let corePart: Substring
    let hasPrerelease: Bool
    if let dashIndex = value.firstIndex(of: "-") {
      corePart = value[..<dashIndex]
      let prereleasePart = value[value.index(after: dashIndex)...]
      guard !prereleasePart.isEmpty else { return nil }
      hasPrerelease = true
    } else {
      corePart = value[...]
      hasPrerelease = false
    }
    let rawSegments = corePart.split(separator: ".", omittingEmptySubsequences: false)
    guard !rawSegments.isEmpty else { return nil }
    var segments: [Int] = []
    segments.reserveCapacity(rawSegments.count)
    for segment in rawSegments {
      guard !segment.isEmpty,
            segment.allSatisfy(\.isASCII),
            segment.allSatisfy(\.isNumber),
            let number = Int(segment)
      else { return nil }
      segments.append(number)
    }
    return ParsedVersion(core: segments, hasPrerelease: hasPrerelease)
  }

  func checkNow() {
    activeCheckTask?.cancel()
    activeCheckTask = Task { [weak self] in
      await self?.check(manual: true)
    }
  }

  func check(manual: Bool) async {
    checkGeneration &+= 1
    let generation = checkGeneration
    if manual { phase = .checking }
    log.notice("Checking VeilHost updates (manual=\(manual, privacy: .public)) via \(self.latestReleaseURL.absoluteString, privacy: .public)")
    do {
      let latest = if let fetchLatestHandler {
        try await fetchLatestHandler(latestReleaseURL)
      } else {
        try await Self.fetchLatest(from: latestReleaseURL, userAgentVersion: currentVersion)
      }
      guard !Task.isCancelled, generation == checkGeneration else { return }
      if let latest, Self.isNewerVersion(latest.version, than: currentVersion) {
        phase = .available(latest)
        log.notice(
          "VeilHost update available (manual=\(manual, privacy: .public)): latest=\(latest.tag, privacy: .public) (\(latest.version, privacy: .public)) > current=\(self.currentVersion, privacy: .public), page=\(latest.pageURL.absoluteString, privacy: .public), autoInstall=false"
        )
      } else {
        let latestLabel = latest.map { "\($0.tag) (\($0.version))" } ?? "none"
        log.notice(
          "VeilHost update check complete (manual=\(manual, privacy: .public)): latest=\(latestLabel, privacy: .public), current=\(self.currentVersion, privacy: .public), status=upToDate"
        )
        if manual {
          phase = .upToDate
          if upToDateResetDelay > .zero {
            try? await Task.sleep(for: upToDateResetDelay)
          }
          if !Task.isCancelled, generation == checkGeneration, phase == .upToDate {
            phase = .idle
          }
        } else {
          phase = .idle
        }
      }
    } catch is CancellationError {
      return
    } catch {
      guard !Task.isCancelled, generation == checkGeneration else { return }
      log.error("VeilHost update check failed (manual=\(manual, privacy: .public)): \(error.localizedDescription, privacy: .public)")
      if manual {
        phase = .failed("无法连接 GitHub Releases")
      }
    }
  }

  func openReleasePage(_ release: Release) {
    let destination = Self.validatedReleasePageURL(release.pageURL.absoluteString) ?? Self.releasesPageURL
    log.notice("Opening VeilHost release page: \(destination.absoluteString, privacy: .public)")
    openURL(destination)
  }

  /// Queries GitHub Releases JSON API for the latest published non-prerelease `host-v*` VeilHost tag.
  @concurrent private static func fetchLatest(from url: URL, userAgentVersion: String) async throws -> Release? {
    guard isAllowedAPIURL(url) else { throw URLError(.unsupportedURL) }
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
    request.setValue("VeilHost/\(userAgentVersion)", forHTTPHeaderField: "User-Agent")
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let http = response as? HTTPURLResponse else {
      throw URLError(.badServerResponse)
    }
    if http.statusCode == 404 {
      return nil
    }
    guard http.statusCode == 200 else {
      throw URLError(.badServerResponse)
    }
    return parseLatestRelease(from: data)
  }
}
