import Foundation
import XCTest
@testable import PinnaceClient

final class CloudflareConfigurationTests: XCTestCase {
  @MainActor
  private func makeIsolatedService(
    oauthClientID: String?,
    oauthRedirectURLString: String?
  ) -> (service: CloudflareRemoteService, cleanup: () -> Void) {
    let suiteName = "com.veil.client.test.cf.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilCFConfig-\(UUID().uuidString)", isDirectory: true)
    let service = CloudflareRemoteService(
      defaults: defaults,
      oauthClientID: oauthClientID,
      oauthRedirectURLString: oauthRedirectURLString,
      keychainService: suiteName,
      fallbackDirectory: tempDir,
      startAutoRefresh: false
    )
    return (
      service,
      {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: tempDir)
      }
    )
  }

  @MainActor
  func testEmptyOAuthConfigurationUsesGracefulAPITokenFallback() async {
    let (service, cleanup) = makeIsolatedService(oauthClientID: "", oauthRedirectURLString: "")
    defer { cleanup() }

    XCTAssertFalse(service.isOAuthConfigured)
    XCTAssertEqual(service.oauthClientID, "")
    XCTAssertNil(service.oauthRedirectURL)
    XCTAssertFalse(service.isSignedIn)
    XCTAssertEqual(service.settingsSummaryText, "未登录")

    await service.signInWithOAuth()
    XCTAssertEqual(
      service.lastError,
      "当前构建未配置 Cloudflare OAuth 客户端与 HTTPS 回调地址，请使用下方的 API 令牌登录。"
    )
  }

  @MainActor
  func testUnexpandedBuildSettingPlaceholdersAreNormalizedToEmpty() {
    let (service, cleanup) = makeIsolatedService(
      oauthClientID: "$(PINNACE_CLOUDFLARE_CLIENT_ID)",
      oauthRedirectURLString: "$(PINNACE_CLOUDFLARE_REDIRECT_URL)"
    )
    defer { cleanup() }

    XCTAssertFalse(service.isOAuthConfigured)
    XCTAssertEqual(service.oauthClientID, "")
    XCTAssertNil(service.oauthRedirectURL)
  }

  @MainActor
  func testValidOAuthConfigurationEnablesOAuthFlow() {
    let (service, cleanup) = makeIsolatedService(
      oauthClientID: "test-client-id",
      oauthRedirectURLString: "https://auth.example.com/cloudflare/callback"
    )
    defer { cleanup() }

    XCTAssertTrue(service.isOAuthConfigured)
    XCTAssertEqual(service.oauthClientID, "test-client-id")
    XCTAssertEqual(
      service.oauthRedirectURL?.absoluteString,
      "https://auth.example.com/cloudflare/callback"
    )
  }

  @MainActor
  func testInvalidRedirectURLDisablesOAuthConfiguration() {
    let cases = [
      "ftp://auth.example.com/cloudflare/callback",
      "https:///cloudflare/callback",
      "not-a-url",
      "veil://oauth/callback",
    ]
    for redirect in cases {
      let (service, cleanup) = makeIsolatedService(
        oauthClientID: "test-client-id",
        oauthRedirectURLString: redirect
      )
      defer { cleanup() }
      XCTAssertFalse(service.isOAuthConfigured, "Expected invalid redirect to disable OAuth: \(redirect)")
      XCTAssertNil(service.oauthRedirectURL, "Expected nil URL for invalid redirect: \(redirect)")
    }
  }

  @MainActor
  func testExpectedOAuthCallbackURLValidation() {
    XCTAssertTrue(
      CloudflareRemoteService.isExpectedOAuthCallbackURL(
        URL(string: "veil://oauth/callback?code=abc&state=xyz")!
      )
    )
    XCTAssertFalse(
      CloudflareRemoteService.isExpectedOAuthCallbackURL(
        URL(string: "other://oauth/callback?code=abc")!
      )
    )
    XCTAssertFalse(
      CloudflareRemoteService.isExpectedOAuthCallbackURL(
        URL(string: "veil://other/callback?code=abc")!
      )
    )
    XCTAssertFalse(
      CloudflareRemoteService.isExpectedOAuthCallbackURL(
        URL(string: "veil://oauth/wrong")!
      )
    )
  }
}
