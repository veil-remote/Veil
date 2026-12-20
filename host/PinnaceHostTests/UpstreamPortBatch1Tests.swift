import Foundation
import PinnaceHostKit
import Testing

@Suite("UpstreamPortBatch1")
nonisolated struct UpstreamPortBatch1Tests {
  @Test("macOS 15.0-15.3 localization fallback reads InfoPlist.strings and prefers CFBundleDisplayName")
  func fallbackReadsInfoPlistStrings() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "veil-loc-strings-\(UUID().uuidString).app")
    defer { try? FileManager.default.removeItem(at: root) }

    let contents = root.appending(path: "Contents")
    let lproj = contents.appending(path: "Resources/zh-Hans.lproj")
    try FileManager.default.createDirectory(at: lproj, withIntermediateDirectories: true)

    let info: [String: Any] = [
      "CFBundleIdentifier": "example.test.strings",
      "CFBundleName": "FallbackName",
    ]
    try (info as NSDictionary).write(to: contents.appending(path: "Info.plist"))

    let strings = """
      "CFBundleDisplayName" = "显示名称";
      "CFBundleName" = "短名称";
      """
    try strings.write(to: lproj.appending(path: "InfoPlist.strings"), atomically: true, encoding: .utf8)

    let bundle = try #require(Bundle(url: root))
    #expect(AppLauncher.fallbackLocalizedAppName(in: bundle, preferredLocalization: "zh-Hans") == "显示名称")
  }

  @Test("macOS 15.0-15.3 localization fallback reads InfoPlist.loctable when InfoPlist.strings is absent")
  func fallbackReadsInfoPlistLoctable() throws {
    let root = FileManager.default.temporaryDirectory
      .appending(path: "veil-loc-table-\(UUID().uuidString).app")
    defer { try? FileManager.default.removeItem(at: root) }

    let contents = root.appending(path: "Contents")
    let resources = contents.appending(path: "Resources")
    try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)

    let info: [String: Any] = [
      "CFBundleIdentifier": "example.test.loctable",
      "CFBundleName": "FallbackName",
    ]
    try (info as NSDictionary).write(to: contents.appending(path: "Info.plist"))

    let loctable: [String: Any] = [
      "zh-Hans": ["CFBundleName": "表内名称"],
      "en": ["CFBundleDisplayName": "Table Display"],
    ]
    try (loctable as NSDictionary).write(to: resources.appending(path: "InfoPlist.loctable"))

    let bundle = try #require(Bundle(url: root))
    #expect(AppLauncher.fallbackLocalizedAppName(in: bundle, preferredLocalization: "zh-Hans") == "表内名称")
    #expect(AppLauncher.fallbackLocalizedAppName(in: bundle, preferredLocalization: "en") == "Table Display")
  }
}
