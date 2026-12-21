import Foundation
import Synchronization
import Testing

@MainActor
@Suite("HostUpdater")
struct HostUpdaterTests {
  @Test("Default URLs point strictly to veil-remote/Veil monorepo releases endpoint")
  func defaultURLsAreVeilMonorepo() {
    let apiURL = HostUpdater.latestReleaseAPIURL.absoluteString
    let releasesURL = HostUpdater.releasesPageURL.absoluteString

    #expect(apiURL == "https://api.github.com/repos/veil-remote/Veil/releases?per_page=20")
    #expect(releasesURL == "https://github.com/veil-remote/Veil/releases")

    for forbidden in ["VeilHost", "hiouttime", "bitnil", "releases.atom", ".dmg"] {
      #expect(!apiURL.localizedCaseInsensitiveContains(forbidden))
      #expect(!releasesURL.localizedCaseInsensitiveContains(forbidden))
    }
  }

  @Test("isAllowedAPIURL accepts only the Veil monorepo releases list endpoint with per_page=20")
  func allowedAPIURLValidation() {
    #expect(HostUpdater.isAllowedAPIURL(URL(string: "https://api.github.com/repos/veil-remote/Veil/releases?per_page=20")!))

    let rejected = [
      "https://api.github.com/repos/veil-remote/VeilHost/releases/latest",
      "https://api.github.com/repos/veil-remote/Veil/releases/latest",
      "https://api.github.com/repos/veil-remote/Veil/releases",
      "https://api.github.com/repos/veil-remote/Veil/releases?per_page=1",
      "https://api.github.com/repos/veil-remote/Veil/releases?per_page=20&page=2",
      "https://api.github.com/repos/hiouttime/PinnaceHost/releases/latest",
      "http://api.github.com/repos/veil-remote/Veil/releases?per_page=20",
      "https://github.com/veil-remote/Veil/releases.atom",
      "https://api.github.com:443/repos/veil-remote/Veil/releases?per_page=20",
    ]
    for raw in rejected {
      #expect(!HostUpdater.isAllowedAPIURL(URL(string: raw)!))
    }
  }

  @Test("validatedReleasePageURL restricts browser destinations to veil-remote/Veil releases")
  func releasePageURLValidation() {
    let valid = HostUpdater.validatedReleasePageURL("  https://github.com/veil-remote/Veil/releases/tag/host-v0.2.0  ")
    #expect(valid?.absoluteString == "https://github.com/veil-remote/Veil/releases/tag/host-v0.2.0")
    #expect(
      HostUpdater.validatedReleasePageURL("https://github.com/veil-remote/Veil/releases")?.absoluteString
        == "https://github.com/veil-remote/Veil/releases"
    )

    let rejected = [
      "https://github.com/veil-remote/VeilHost/releases/tag/v0.1.0",
      "https://github.com/hiouttime/PinnaceHost/releases/tag/v0.1.7",
      "https://example.com/releases/tag/host-v0.2.0",
      "http://github.com/veil-remote/Veil/releases/tag/host-v0.2.0",
      "https://github.com/veil-remote/Veil/releases/../hiouttime",
      "https://github.com/veil-remote/Veil/releases/tag/../../archive/main.zip",
      "https://github.com/veil-remote/Veil",
      "",
      nil,
    ]
    for raw in rejected {
      #expect(HostUpdater.validatedReleasePageURL(raw) == nil)
    }
  }

  @Test("parseLatestRelease supports host-v* and unified v* releases, ignores ios-v*/android-v*/legacy v0.1.0, and sanitizes html_url")
  func parseJSONReleaseArray() {
    let mixedJSON = Data("""
      [
        {
          "tag_name": "android-v9.9.9",
          "html_url": "https://github.com/veil-remote/Veil/releases/tag/android-v9.9.9",
          "draft": false,
          "prerelease": false
        },
        {
          "tag_name": "ios-v8.8.8",
          "html_url": "https://github.com/veil-remote/Veil/releases/tag/ios-v8.8.8",
          "draft": false,
          "prerelease": false
        },
        {
          "tag_name": "v0.1.0",
          "html_url": "https://github.com/veil-remote/Veil/releases/tag/v0.1.0",
          "draft": false,
          "prerelease": false
        },
        {
          "tag_name": "v0.1.1",
          "html_url": "https://github.com/veil-remote/Veil/releases/tag/v0.1.1",
          "draft": false,
          "prerelease": false
        },
        {
          "tag_name": "host-v0.9.0",
          "html_url": "https://github.com/veil-remote/Veil/releases/tag/host-v0.9.0",
          "draft": true,
          "prerelease": false
        },
        {
          "tag_name": "host-v0.9.0-rc.1",
          "html_url": "https://github.com/veil-remote/Veil/releases/tag/host-v0.9.0-rc.1",
          "draft": false,
          "prerelease": true
        },
        {
          "tag_name": "host-v0.1.5",
          "html_url": "https://github.com/veil-remote/Veil/releases/tag/host-v0.1.5",
          "draft": false,
          "prerelease": false
        },
        {
          "tag_name": "host-v0.2.0",
          "html_url": "https://github.com/hiouttime/PinnaceHost/releases/tag/host-v0.2.0",
          "draft": false,
          "prerelease": false
        }
      ]
      """.utf8)
    let picked = HostUpdater.parseLatestRelease(from: mixedJSON)
    #expect(picked?.tag == "host-v0.2.0")
    #expect(picked?.version == "0.2.0")
    #expect(picked?.pageURL.absoluteString == "https://github.com/veil-remote/Veil/releases/tag/host-v0.2.0")

    let unifiedJSON = Data("""
      [
        {
          "tag_name": "v0.1.0",
          "html_url": "https://github.com/veil-remote/Veil/releases/tag/v0.1.0",
          "draft": false,
          "prerelease": false
        },
        {
          "tag_name": "v0.1.1",
          "html_url": "https://github.com/veil-remote/Veil/releases/tag/v0.1.1",
          "draft": false,
          "prerelease": false
        }
      ]
      """.utf8)
    let unified = HostUpdater.parseLatestRelease(from: unifiedJSON)
    #expect(unified?.tag == "v0.1.1")
    #expect(unified?.version == "0.1.1")
    #expect(unified?.pageURL.absoluteString == "https://github.com/veil-remote/Veil/releases/tag/v0.1.1")

    let nonHostOnlyJSON = Data("""
      [
        {
          "tag_name": "ios-v1.0.0",
          "html_url": "https://github.com/veil-remote/Veil/releases/tag/ios-v1.0.0",
          "draft": false,
          "prerelease": false
        },
        {
          "tag_name": "android-v1.0.0",
          "html_url": "https://github.com/veil-remote/Veil/releases/tag/android-v1.0.0",
          "draft": false,
          "prerelease": false
        },
        {
          "tag_name": "v0.1.0",
          "html_url": "https://github.com/veil-remote/Veil/releases/tag/v0.1.0",
          "draft": false,
          "prerelease": false
        }
      ]
      """.utf8)
    #expect(HostUpdater.parseLatestRelease(from: nonHostOnlyJSON) == nil)
    #expect(HostUpdater.parseLatestRelease(from: Data("{}".utf8)) == nil)

    let caseInsensitiveJSON = Data("""
      [
        {
          "tag_name": "HOST-V0.3.1",
          "html_url": "https://github.com/veil-remote/Veil/releases/tag/HOST-V0.3.1",
          "draft": false,
          "prerelease": false
        }
      ]
      """.utf8)
    let upper = HostUpdater.parseLatestRelease(from: caseInsensitiveJSON)
    #expect(upper?.tag == "HOST-V0.3.1")
    #expect(upper?.version == "0.3.1")
  }

  @Test("isNewerVersion compares numeric semver components with optional host-v prefix")
  func semverComparison() {
    #expect(!HostUpdater.isNewerVersion("0.1.0", than: "0.1.4"))
    #expect(!HostUpdater.isNewerVersion("host-v0.1.0", than: "0.1.4"))
    #expect(!HostUpdater.isNewerVersion("0.1.4", than: "0.1.4"))
    #expect(!HostUpdater.isNewerVersion("0.1.4-rc.1", than: "0.1.4"))
    #expect(HostUpdater.isNewerVersion("0.1.4", than: "0.1.4-rc.1"))
    #expect(HostUpdater.isNewerVersion("host-v0.1.5", than: "0.1.4"))
    #expect(HostUpdater.isNewerVersion("0.1.10", than: "0.1.4"))
    #expect(HostUpdater.isNewerVersion("0.2.0", than: "host-v0.1.4"))
    #expect(!HostUpdater.isNewerVersion("invalid", than: "0.1.4"))
  }

  @Test("Updater disables in-place install, ignores older host-v0.1.0 on 0.1.4, and opens validated Veil page")
  func updaterBehaviorCheckOnly() async {
    let requestedURLs = Mutex<[URL]>([])
    var openedURLs: [URL] = []

    let upToDateUpdater = HostUpdater(
      currentVersion: "0.1.4",
      upToDateResetDelay: .zero,
      openURL: { openedURLs.append($0) },
      fetchLatest: { url in
        requestedURLs.withLock { $0.append(url) }
        return HostUpdater.Release(
          version: "0.1.0",
          tag: "host-v0.1.0",
          pageURL: URL(string: "https://github.com/veil-remote/Veil/releases/tag/host-v0.1.0")!
        )
      }
    )

    #expect(!upToDateUpdater.canInstallInPlace)
    #expect(upToDateUpdater.latestReleaseURL == HostUpdater.latestReleaseAPIURL)

    await upToDateUpdater.check(manual: false)
    #expect(upToDateUpdater.phase == .idle)
    #expect(openedURLs.isEmpty)

    await upToDateUpdater.check(manual: true)
    #expect(upToDateUpdater.phase == .idle)
    #expect(openedURLs.isEmpty)
    #expect(requestedURLs.withLock { $0 } == [HostUpdater.latestReleaseAPIURL, HostUpdater.latestReleaseAPIURL])

    var availableOpenedURLs: [URL] = []
    let availableRequestedURLs = Mutex<[URL]>([])
    let availableUpdater = HostUpdater(
      currentVersion: "0.1.4",
      upToDateResetDelay: .zero,
      openURL: { availableOpenedURLs.append($0) },
      fetchLatest: { url in
        availableRequestedURLs.withLock { $0.append(url) }
        return HostUpdater.Release(
          version: "0.2.0",
          tag: "host-v0.2.0",
          pageURL: URL(string: "https://github.com/veil-remote/Veil/releases/tag/host-v0.2.0")!
        )
      }
    )

    await availableUpdater.check(manual: true)
    guard case .available(let release) = availableUpdater.phase else {
      Issue.record("Expected .available phase for host-v0.2.0 > 0.1.4")
      return
    }
    #expect(!availableUpdater.canInstallInPlace)
    #expect(availableRequestedURLs.withLock { $0 } == [HostUpdater.latestReleaseAPIURL])

    availableUpdater.openReleasePage(release)
    #expect(availableOpenedURLs == [URL(string: "https://github.com/veil-remote/Veil/releases/tag/host-v0.2.0")!])

    let forged = HostUpdater.Release(
      version: "0.1.7",
      tag: "host-v0.1.7",
      pageURL: URL(string: "https://github.com/hiouttime/PinnaceHost/releases/tag/v0.1.7")!
    )
    availableUpdater.openReleasePage(forged)
    #expect(availableOpenedURLs.last == HostUpdater.releasesPageURL)
  }
}
