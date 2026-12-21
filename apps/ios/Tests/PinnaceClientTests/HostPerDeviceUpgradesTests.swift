import Foundation
import PinnaceProtocol
import SwiftUI
import UIKit
import XCTest
@testable import PinnaceClient

@MainActor
final class HostPerDeviceUpgradesTests: XCTestCase {
  // MARK: - Helpers

  private func makeTempDir(_ label: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilPerDevice-\(label)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  private func makeIsolatedDefaults(_ label: String) throws -> (defaults: UserDefaults, suiteName: String) {
    let suite = "com.veil.client.test.\(label).\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    return (defaults, suite)
  }

  private func makeTestSession(
    tempDir: URL,
    store: TrustedHostStore? = nil
  ) throws -> PinnaceSessionClient {
    let identity = try TransportIdentity.generate()
    let resolvedStore = store ?? TrustedHostStore(
      service: "com.veil.client.test.pd.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    return PinnaceSessionClient(
      identity: identity,
      trustedStore: resolvedStore,
      observeClipboardLifecycleNotifications: false
    )
  }

  private func makeSevereCongestionSnapshot() -> StreamQualitySnapshot {
    StreamQualitySnapshot(
      rttMs: 280,
      queueDelayMs: 180,
      jitterMs: 90,
      bitrateKbps: 1500,
      decodeFPS: 24,
      packetsInWindow: 25,
      recentDroppedFrames: 6,
      recentNeedsKeyframe: 2,
      recentRendererFlushes: 1,
      totalDroppedFrames: 6,
      totalStutterEvents: 6,
      pipThrottledFrames: 0,
      carrier: .quic,
      hostQuality: nil,
      adaptiveTierName: nil,
      isAdaptiveDegraded: false,
      appliedMaxBitrateBps: nil,
      isPiPPowerSaving: false,
      health: .poor
    )
  }

  private func rgbComponents(of color: Color, traits: UITraitCollection) -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
    let uiColor = UIColor(color).resolvedColor(with: traits)
    var r: CGFloat = 0
    var g: CGFloat = 0
    var b: CGFloat = 0
    var a: CGFloat = 0
    XCTAssertTrue(uiColor.getRed(&r, green: &g, blue: &b, alpha: &a))
    return (r, g, b, a)
  }

  // MARK: - 1. Dynamic Island Adjacent Shortcut Slots

  func testDynamicIslandCornerSlotsGeometryZeroOverlapAndFlipStabilityAcrossAllIPhoneModels() throws {
    struct DeviceSpec {
      let name: String
      let size: CGSize
      let cutoutInset: CGFloat
      let safeBottom: CGFloat
      let expectedDiameter: CGFloat
      let expectedVerticalInset: CGFloat
      let expectedIslandEdgeGap: CGFloat
      let expectedCenterGap: CGFloat
    }

    let devices: [DeviceSpec] = [
      DeviceSpec(
        name: "iPhone mini / X (375pt)",
        size: CGSize(width: 812, height: 375),
        cutoutInset: 44,
        safeBottom: 21,
        expectedDiameter: 38,
        expectedVerticalInset: 76.5,
        expectedIslandEdgeGap: 10,
        expectedCenterGap: 146
      ),
      DeviceSpec(
        name: "iPhone 15 / 16 Pro (393pt)",
        size: CGSize(width: 852, height: 393),
        cutoutInset: 59,
        safeBottom: 21,
        expectedDiameter: 40,
        expectedVerticalInset: 83.5,
        expectedIslandEdgeGap: 10,
        expectedCenterGap: 146
      ),
      DeviceSpec(
        name: "iPhone 17 / 17 Pro (402pt)",
        size: CGSize(width: 874, height: 402),
        cutoutInset: 62,
        safeBottom: 20,
        expectedDiameter: 40,
        expectedVerticalInset: 88.0,
        expectedIslandEdgeGap: 10,
        expectedCenterGap: 146
      ),
      DeviceSpec(
        name: "Future Deep-Island (410pt)",
        size: CGSize(width: 900, height: 410),
        cutoutInset: 70,
        safeBottom: 21,
        expectedDiameter: 40,
        expectedVerticalInset: 92.0,
        expectedIslandEdgeGap: 10,
        expectedCenterGap: 146
      ),
      DeviceSpec(
        name: "iPhone 15 Pro Max / 16 Plus (430pt)",
        size: CGSize(width: 932, height: 430),
        cutoutInset: 59,
        safeBottom: 21,
        expectedDiameter: 42,
        expectedVerticalInset: 100.0,
        expectedIslandEdgeGap: 10,
        expectedCenterGap: 146
      ),
      DeviceSpec(
        name: "iPhone 16 / 17 Pro Max (440pt)",
        size: CGSize(width: 956, height: 440),
        cutoutInset: 62,
        safeBottom: 20,
        expectedDiameter: 42,
        expectedVerticalInset: 105.0,
        expectedIslandEdgeGap: 10,
        expectedCenterGap: 146
      ),
    ]

    for device in devices {
      let midY = device.size.height * 0.5
      let leftGeo = try XCTUnwrap(
        LandscapeIslandShortcutGeometry.resolve(
          screenSize: device.size,
          leadingCutoutInset: device.cutoutInset,
          trailingCutoutInset: 0
        ),
        "\(device.name) island-left must resolve geometry"
      )
      let rightGeo = try XCTUnwrap(
        LandscapeIslandShortcutGeometry.resolve(
          screenSize: device.size,
          leadingCutoutInset: 0,
          trailingCutoutInset: device.cutoutInset
        ),
        "\(device.name) island-right must resolve geometry"
      )

      // Exact vertical symmetry across 180° rotation (zero jump)
      XCTAssertEqual(leftGeo.topSlotFrame.minY, rightGeo.topSlotFrame.minY, accuracy: 0.001, device.name)
      XCTAssertEqual(leftGeo.bottomSlotFrame.minY, rightGeo.bottomSlotFrame.minY, accuracy: 0.001, device.name)
      XCTAssertEqual(leftGeo.topSlotFrame.height, rightGeo.topSlotFrame.height, accuracy: 0.001, device.name)
      XCTAssertEqual(leftGeo.bottomSlotFrame.height, rightGeo.bottomSlotFrame.height, accuracy: 0.001, device.name)
      XCTAssertEqual(leftGeo.islandEdgeGap, rightGeo.islandEdgeGap, accuracy: 0.001, device.name)

      for (label, geo, isIslandOnRight) in [
        ("\(device.name) [island-left]", leftGeo, false),
        ("\(device.name) [island-right]", rightGeo, true),
      ] {
        XCTAssertEqual(geo.buttonDiameter, device.expectedDiameter, accuracy: 0.001, label)
        XCTAssertEqual(geo.verticalEdgeInset, device.expectedVerticalInset, accuracy: 0.001, label)
        XCTAssertEqual(geo.islandEdgeGap, device.expectedIslandEdgeGap, accuracy: 0.001, label)
        XCTAssertEqual(geo.centerReservedGap, device.expectedCenterGap, accuracy: 0.001, label)
        XCTAssertEqual(geo.topSlotFrame.maxY, midY - 73, accuracy: 0.001, label)
        XCTAssertEqual(geo.bottomSlotFrame.minY, midY + 73, accuracy: 0.001, label)
        XCTAssertEqual((midY - 63) - geo.topSlotFrame.maxY, 10, accuracy: 0.001, label)
        XCTAssertEqual(geo.bottomSlotFrame.minY - (midY + 63), 10, accuracy: 0.001, label)
        XCTAssertGreaterThanOrEqual(geo.topSlotFrame.minY, 0, label)
        XCTAssertLessThanOrEqual(geo.bottomSlotFrame.maxY, device.size.height, label)

        let cutoutX: CGFloat = isIslandOnRight ? (device.size.width - device.cutoutInset) : 0
        let expectedCenterX: CGFloat = isIslandOnRight
          ? (device.size.width - device.cutoutInset * 0.5)
          : (device.cutoutInset * 0.5)
        XCTAssertEqual(geo.topSlotFrame.midX, expectedCenterX, accuracy: 0.001, label)
        XCTAssertEqual(geo.bottomSlotFrame.midX, expectedCenterX, accuracy: 0.001, label)

        // Must clear the 126pt physical Dynamic Island capsule [midY - 63, midY + 63] with zero overlap.
        let islandRect = CGRect(
          x: cutoutX,
          y: midY - LandscapeIslandShortcutGeometry.physicalDynamicIslandSpan * 0.5,
          width: device.cutoutInset,
          height: LandscapeIslandShortcutGeometry.physicalDynamicIslandSpan
        )
        XCTAssertFalse(geo.topSlotFrame.intersects(islandRect), "\(label) top slot overlapped 126pt Dynamic Island")
        XCTAssertFalse(geo.bottomSlotFrame.intersects(islandRect), "\(label) bottom slot overlapped 126pt Dynamic Island")

        // Slots stay strictly inside the hardware cutout strip.
        XCTAssertGreaterThanOrEqual(geo.topSlotFrame.minX, cutoutX, label)
        XCTAssertLessThanOrEqual(geo.topSlotFrame.maxX, cutoutX + device.cutoutInset, label)
        XCTAssertGreaterThanOrEqual(geo.bottomSlotFrame.minX, cutoutX, label)
        XCTAssertLessThanOrEqual(geo.bottomSlotFrame.maxX, cutoutX + device.cutoutInset, label)

        let leadingCutout = isIslandOnRight ? 0 : device.cutoutInset
        let trailingCutout = isIslandOnRight ? device.cutoutInset : 0
        let safeAreaFrame = CGRect(
          x: leadingCutout,
          y: 0,
          width: device.size.width - leadingCutout - trailingCutout,
          height: device.size.height - device.safeBottom
        )
        let videoFrame = ViewportInputCoordinateMapper.videoContainerFrame(
          in: CGRect(origin: .zero, size: device.size),
          safeAreaLayoutFrame: safeAreaFrame,
          reservedBottomHeight: 0,
          enforceLandscapeSideMargin: true,
          leadingReservedSideWidth: SessionBottomBarLayout.landscapeSideReservedWidth(forCutoutInset: leadingCutout),
          trailingReservedSideWidth: SessionBottomBarLayout.landscapeTrailingReservedWidth(
            forTrailingCutoutInset: trailingCutout,
            screenHeight: device.size.height
          )
        )

        // Zero overlap with Mac video canvas (even with ±2pt HUD hit-test expansion).
        for slot in [geo.topSlotFrame, geo.bottomSlotFrame] {
          XCTAssertFalse(slot.insetBy(dx: -2, dy: -2).intersects(videoFrame), "\(label) overlapped video canvas")
        }

        // Zero overlap with right rail for both Touch Bar states (even with ±2pt HUD hit-test expansion).
        for showsTouchBar in [false, true] {
          let rail = SessionBottomBarLayout.rightRailGeometry(
            screenHeight: device.size.height,
            showsTouchBar: showsTouchBar,
            trailingCutoutInset: trailingCutout
          )
          for railRect in rail.interactiveGroupRects(inScreenWidth: device.size.width) {
            let expandedRail = railRect.insetBy(dx: -2, dy: -2)
            XCTAssertFalse(expandedRail.intersects(geo.topSlotFrame.insetBy(dx: -2, dy: -2)), "\(label) top slot overlapped right rail")
            XCTAssertFalse(expandedRail.intersects(geo.bottomSlotFrame.insetBy(dx: -2, dy: -2)), "\(label) bottom slot overlapped right rail")
          }
        }
      }
    }

    // Hidden on iPad, iPhone SE (no cutout), portrait, and external display trackpad mode.
    XCTAssertNil(LandscapeIslandShortcutGeometry.resolve(screenSize: CGSize(width: 1210, height: 834), leadingCutoutInset: 62, trailingCutoutInset: 0, isPad: true))
    XCTAssertNil(LandscapeIslandShortcutGeometry.resolve(screenSize: CGSize(width: 667, height: 375), leadingCutoutInset: 0, trailingCutoutInset: 0))
    XCTAssertNil(LandscapeIslandShortcutGeometry.resolve(screenSize: CGSize(width: 402, height: 874), leadingCutoutInset: 0, trailingCutoutInset: 62))
    XCTAssertNil(LandscapeIslandShortcutGeometry.resolve(screenSize: CGSize(width: 874, height: 402), leadingCutoutInset: 0, trailingCutoutInset: 62, isExternalDisplayTrackpadMode: true))
  }

  func testDynamicIslandHitTestingRespectsNoneSlotsAndDrawerPresentation() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let size = CGSize(width: 874, height: 402)
    let hudWindow = PassthroughHUDWindow(windowScene: scene)
    hudWindow.bounds = CGRect(origin: .zero, size: size)
    let rootVC = UIViewController()
    rootVC.view.frame = CGRect(origin: .zero, size: size)
    hudWindow.rootViewController = rootVC
    hudWindow.isHUDInteractive = true
    hudWindow.isHidden = false
    defer { hudWindow.isHidden = true }

    let geo = try XCTUnwrap(
      LandscapeIslandShortcutGeometry.resolve(
        screenSize: size,
        leadingCutoutInset: 0,
        trailingCutoutInset: 62
      )
    )
    let topCenter = CGPoint(x: geo.topSlotFrame.midX, y: geo.topSlotFrame.midY)
    let bottomCenter = CGPoint(x: geo.bottomSlotFrame.midX, y: geo.bottomSlotFrame.midY)
    let islandCenter = CGPoint(x: geo.topSlotFrame.midX, y: size.height * 0.5)
    let islandTopEdge = CGPoint(x: geo.topSlotFrame.midX, y: size.height * 0.5 - 63)
    let islandBottomEdge = CGPoint(x: geo.topSlotFrame.midX, y: size.height * 0.5 + 63)

    // 1. Both slots configured, drawer closed -> top & bottom hit-test, island center and physical edges pass through.
    hudWindow.interactiveRectsInWindow = SessionBottomBarLayout.fallbackInteractiveRects(
      screenSize: size,
      safeAreaBottom: 20,
      showsTouchBar: false,
      leadingCutoutInset: 0,
      trailingCutoutInset: 62,
      isDrawerPresented: false,
      islandShortcuts: HostIslandShortcuts(topSlot: .copy, bottomSlot: .paste)
    )
    XCTAssertNotNil(hudWindow.hitTest(topCenter, with: nil))
    XCTAssertNotNil(hudWindow.hitTest(bottomCenter, with: nil))
    XCTAssertNil(hudWindow.hitTest(islandCenter, with: nil))
    XCTAssertNil(hudWindow.hitTest(islandTopEdge, with: nil))
    XCTAssertNil(hudWindow.hitTest(islandBottomEdge, with: nil))

    // 2. Top slot = .none, bottom slot = .screenshot -> only bottom hit-tests.
    hudWindow.interactiveRectsInWindow = SessionBottomBarLayout.fallbackInteractiveRects(
      screenSize: size,
      safeAreaBottom: 20,
      showsTouchBar: false,
      leadingCutoutInset: 0,
      trailingCutoutInset: 62,
      isDrawerPresented: false,
      islandShortcuts: HostIslandShortcuts(topSlot: .none, bottomSlot: .screenshot)
    )
    XCTAssertNil(hudWindow.hitTest(topCenter, with: nil))
    XCTAssertNotNil(hudWindow.hitTest(bottomCenter, with: nil))

    // 3. Drawer open -> BOTH island slots pass through (zero swallowed taps).
    hudWindow.interactiveRectsInWindow = SessionBottomBarLayout.fallbackInteractiveRects(
      screenSize: size,
      safeAreaBottom: 20,
      showsTouchBar: true,
      leadingCutoutInset: 0,
      trailingCutoutInset: 62,
      isDrawerPresented: true,
      islandShortcuts: HostIslandShortcuts(topSlot: .copy, bottomSlot: .paste)
    )
    XCTAssertNil(hudWindow.hitTest(topCenter, with: nil))
    XCTAssertNil(hudWindow.hitTest(bottomCenter, with: nil))

    // 4. External display trackpad mode -> zero island rects even if configured.
    hudWindow.interactiveRectsInWindow = SessionBottomBarLayout.fallbackInteractiveRects(
      screenSize: size,
      safeAreaBottom: 20,
      showsTouchBar: false,
      leadingCutoutInset: 0,
      trailingCutoutInset: 62,
      isDrawerPresented: false,
      islandShortcuts: HostIslandShortcuts(topSlot: .copy, bottomSlot: .paste),
      isExternalDisplayTrackpadMode: true
    )
    XCTAssertNil(hudWindow.hitTest(topCenter, with: nil))
    XCTAssertNil(hudWindow.hitTest(bottomCenter, with: nil))
  }

  func testAllTwelveIslandShortcutActionsDispatchCorrectly() {
    XCTAssertEqual(IslandShortcutAction.allCases.count, 12)
    XCTAssertEqual(HostIslandShortcuts.default, HostIslandShortcuts(topSlot: .copy, bottomSlot: .paste))

    for action in IslandShortcutAction.allCases {
      var dismissCount = 0
      var combos: [([UInt32], UInt32)] = []
      var taps: [UInt32] = []
      var keyboardCount = 0
      var screenshotCount = 0
      var disconnectCount = 0
      var libraryCount = 0
      var muteToggleCount = 0

      IslandShortcutDispatcher.perform(
        action,
        dismissActivePopover: { dismissCount += 1 },
        sendKeyCombo: { mods, sym in combos.append((mods, sym)) },
        sendKeyTap: { sym in taps.append(sym) },
        toggleKeyboard: { keyboardCount += 1 },
        requestScreenshotShare: { screenshotCount += 1 },
        requestDisconnect: { disconnectCount += 1 },
        openLibrary: { libraryCount += 1 },
        toggleHostMute: { muteToggleCount += 1 }
      )

      switch action {
      case .none:
        XCTAssertEqual(dismissCount, 0)
        XCTAssertTrue(combos.isEmpty && taps.isEmpty)
        XCTAssertEqual(keyboardCount + screenshotCount + disconnectCount + libraryCount + muteToggleCount, 0)
      case .copy:
        XCTAssertEqual(dismissCount, 1)
        XCTAssertEqual(combos.count, 1)
        XCTAssertEqual(combos[0].0, [Keysym.commandLeft])
        XCTAssertEqual(combos[0].1, UInt32(UnicodeScalar("c").value))
      case .paste:
        XCTAssertEqual(dismissCount, 1)
        XCTAssertEqual(combos.count, 1)
        XCTAssertEqual(combos[0].0, [Keysym.commandLeft])
        XCTAssertEqual(combos[0].1, UInt32(UnicodeScalar("v").value))
      case .undo:
        XCTAssertEqual(dismissCount, 1)
        XCTAssertEqual(combos.count, 1)
        XCTAssertEqual(combos[0].0, [Keysym.commandLeft])
        XCTAssertEqual(combos[0].1, UInt32(UnicodeScalar("z").value))
      case .appSwitch:
        XCTAssertEqual(dismissCount, 1)
        XCTAssertEqual(combos.count, 1)
        XCTAssertEqual(combos[0].0, [Keysym.commandLeft])
        XCTAssertEqual(combos[0].1, Keysym.tab)
      case .spotlight:
        XCTAssertEqual(dismissCount, 1)
        XCTAssertEqual(combos.count, 1)
        XCTAssertEqual(combos[0].0, [Keysym.commandLeft])
        XCTAssertEqual(combos[0].1, UInt32(UnicodeScalar(" ").value))
      case .escape:
        XCTAssertEqual(dismissCount, 1)
        XCTAssertEqual(taps, [Keysym.escape])
      case .keyboard:
        XCTAssertEqual(dismissCount, 1)
        XCTAssertEqual(keyboardCount, 1)
      case .screenshot:
        XCTAssertEqual(dismissCount, 1)
        XCTAssertEqual(screenshotCount, 1)
      case .disconnect:
        XCTAssertEqual(dismissCount, 1)
        XCTAssertEqual(disconnectCount, 1)
      case .appLibrary:
        XCTAssertEqual(dismissCount, 1)
        XCTAssertEqual(libraryCount, 1)
      case .toggleHostMute:
        XCTAssertEqual(dismissCount, 1)
        XCTAssertEqual(muteToggleCount, 1)
      case .custom:
        XCTFail("preset allCases must not include .custom")
      }
    }
  }

  func testAllIslandShortcutKeycapLabelsAndNoPictorialIconPresentation() {
    let expectedLabels: [(IslandShortcutAction, String, String)] = [
      (.none, "", "无（不显示）"),
      (.copy, "⌘C", "复制 (⌘C)"),
      (.paste, "⌘V", "粘贴 (⌘V)"),
      (.undo, "⌘Z", "撤销 (⌘Z)"),
      (.appSwitch, "⌘⇥", "切换应用 (⌘⇥)"),
      (.spotlight, "⌘␣", "聚焦搜索 (⌘␣)"),
      (.screenshot, "⇧⌘4", "截屏分享 (⇧⌘4)"),
      (.escape, "Esc", "Esc"),
      (.keyboard, "键盘", "键盘"),
      (.appLibrary, "应用", "应用库"),
      (.toggleHostMute, "静音", "静音 Mac"),
      (.disconnect, "断开", "断开连接"),
    ]
    XCTAssertEqual(expectedLabels.count, IslandShortcutAction.allCases.count)

    for (action, expectedKeycap, expectedTitle) in expectedLabels {
      XCTAssertEqual(action.keycapLabel, expectedKeycap, "Mismatch keycapLabel for \(action)")
      XCTAssertEqual(action.title, expectedTitle, "Mismatch title for \(action)")
      if action.isVisible {
        XCTAssertFalse(action.keycapLabel.isEmpty, "\(action) must have a non-empty keycap label")
      }
    }

    XCTAssertEqual(IslandShortcutAction.toggleHostMute.keycapLabel(muteHostAudio: true), "静音")
    XCTAssertEqual(IslandShortcutAction.toggleHostMute.keycapLabel(muteHostAudio: false), "同响")

    for diameter in [CGFloat(38), CGFloat(40), CGFloat(42)] {
      for muteHostAudio in [true, false] {
        for action in IslandShortcutAction.allCases where action.isVisible {
          let presentation = LandscapeIslandShortcutButtonPresentation.resolve(
            for: action,
            diameter: diameter,
            muteHostAudio: muteHostAudio
          )
          XCTAssertFalse(presentation.label.isEmpty, "\(action) label must not be empty")
          XCTAssertEqual(presentation.label, action.keycapLabel(muteHostAudio: muteHostAudio))
          XCTAssertFalse(presentation.usesPictorialSymbol, "\(action) must not render pictorial SF Symbol icons")
          XCTAssertEqual(presentation.minimumScaleFactor, 0.62, accuracy: 0.001)
          XCTAssertTrue((11.5...14.0).contains(presentation.fontSize), "\(action) fontSize \(presentation.fontSize) out of range")
        }
      }
    }
  }

  func testPerDeviceIslandShortcutsPersistenceAndIsolationAcrossUpsert() throws {
    let tempDir = try makeTempDir("island")
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let (defaults, suite) = try makeIsolatedDefaults("island")
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = TrustedHostStore(
      service: "com.veil.client.test.island.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let hostA = TrustedHost(hostKey: "host-a-key", name: "MacBook Pro", addresses: [HostEndpoint(host: "192.168.1.10")])
    let hostB = TrustedHost(hostKey: "host-b-key", name: "Mac mini", addresses: [HostEndpoint(host: "192.168.1.20")])
    try store.upsert(hostA)
    try store.upsert(hostB)

    let settings = AppSettings(defaults: defaults)
    XCTAssertEqual(settings.islandShortcuts(for: hostA.hostKey), .default)
    XCTAssertEqual(settings.islandShortcuts(for: hostB.hostKey), .default)

    let customA = HostIslandShortcuts(topSlot: .spotlight, bottomSlot: .toggleHostMute)
    let disabledB = HostIslandShortcuts.disabled
    settings.setIslandShortcuts(customA, for: hostA.hostKey)
    settings.setIslandShortcuts(disabledB, for: hostB.hostKey)
    try store.updateIslandShortcuts(hostKey: hostA.hostKey, shortcuts: customA)
    try store.updateIslandShortcuts(hostKey: hostB.hostKey, shortcuts: disabledB)

    // Reconnect upsert with nil slot fields must NOT erase explicit `.none` or custom slots.
    try store.upsert(TrustedHost(hostKey: hostA.hostKey, name: "MacBook Pro", addresses: [HostEndpoint(host: "192.168.1.11")]))
    try store.upsert(TrustedHost(hostKey: hostB.hostKey, name: "Mac mini", addresses: [HostEndpoint(host: "192.168.1.21")]))

    let reloadedA = try XCTUnwrap(store.host(forKey: hostA.hostKey))
    let reloadedB = try XCTUnwrap(store.host(forKey: hostB.hostKey))
    XCTAssertEqual(reloadedA.resolvedIslandShortcuts, customA)
    XCTAssertEqual(reloadedB.islandTopSlot, Optional.some(IslandShortcutAction.none))
    XCTAssertEqual(reloadedB.islandBottomSlot, Optional.some(IslandShortcutAction.none))
    XCTAssertEqual(reloadedB.resolvedIslandShortcuts, disabledB)

    let reloadedSettings = AppSettings(defaults: defaults)
    XCTAssertEqual(reloadedSettings.islandShortcuts(for: hostA.hostKey), customA)
    XCTAssertEqual(reloadedSettings.islandShortcuts(for: hostB.hostKey), disabledB)

    // Fresh AppSettings hydrates from TrustedHostStore when UserDefaults is empty.
    let (freshDefaults, freshSuite) = try makeIsolatedDefaults("island-hydrate")
    defer { freshDefaults.removePersistentDomain(forName: freshSuite) }
    let hydrated = AppSettings(defaults: freshDefaults)
    hydrated.hydrateDeviceSettings(from: store.all())
    XCTAssertEqual(hydrated.islandShortcuts(for: hostA.hostKey), customA)
    XCTAssertEqual(hydrated.islandShortcuts(for: hostB.hostKey), disabledB)
  }

  func testLegacyTwoSlotJSONMigrationTwoFourToggleAndSingleSlotReplacement() throws {
    // 1. Legacy 2-slot HostIslandShortcuts JSON without slotCount / outer slots migrates cleanly.
    let legacyShortcutJSON = Data(#"{"topSlot":"spotlight","bottomSlot":"toggleHostMute"}"#.utf8)
    let migrated = try JSONDecoder().decode(HostIslandShortcuts.self, from: legacyShortcutJSON)
    XCTAssertEqual(migrated.slotCount, .two)
    XCTAssertEqual(migrated.topSlot, .spotlight)
    XCTAssertEqual(migrated.bottomSlot, .toggleHostMute)
    XCTAssertEqual(migrated.topOuterSlot, .undo)
    XCTAssertEqual(migrated.bottomOuterSlot, .appSwitch)
    XCTAssertEqual(migrated.activeSlots, [.topInner, .bottomInner])

    // 1b. Unknown slotCount raw value safely falls back to `.two`.
    let unknownCountJSON = Data(#"{"slotCount":99,"topSlot":"escape","bottomSlot":"copy"}"#.utf8)
    let fallback = try JSONDecoder().decode(HostIslandShortcuts.self, from: unknownCountJSON)
    XCTAssertEqual(fallback.slotCount, .two)
    XCTAssertEqual(fallback.topSlot, .escape)
    XCTAssertEqual(fallback.bottomSlot, .copy)
    XCTAssertEqual(fallback.topOuterSlot, .undo)
    XCTAssertEqual(fallback.bottomOuterSlot, .appSwitch)

    // 2. Legacy TrustedHost JSON without islandSlotCount / islandTopOuterSlot / islandBottomOuterSlot migrates cleanly.
    let legacyHostJSON = Data(
      #"""
      {
        "hostKey": "legacy-host-key",
        "name": "Old Mac",
        "addresses": [{"host": "192.168.1.50", "port": 5988}],
        "platform": 1,
        "lastConnectedAt": 0,
        "islandTopSlot": "screenshot",
        "islandBottomSlot": "keyboard"
      }
      """#.utf8
    )
    let decodedHost = try JSONDecoder().decode(TrustedHost.self, from: legacyHostJSON)
    XCTAssertNil(decodedHost.islandSlotCount)
    XCTAssertNil(decodedHost.islandTopOuterSlot)
    XCTAssertNil(decodedHost.islandBottomOuterSlot)
    XCTAssertTrue(decodedHost.hasCustomIslandShortcuts)
    XCTAssertEqual(
      decodedHost.resolvedIslandShortcuts,
      HostIslandShortcuts(slotCount: .two, topSlot: .screenshot, bottomSlot: .keyboard, topOuterSlot: .undo, bottomOuterSlot: .appSwitch)
    )

    // 3. 2 <-> 4 toggle preserves outer slots and `hasAnyVisibleSlot` only inspects active slots.
    var config = HostIslandShortcuts.default
    XCTAssertEqual(config.slotCount, .two)
    XCTAssertEqual(config.activeSlots, [.topInner, .bottomInner])
    config = config.updating(slotCount: .four)
    XCTAssertEqual(config.activeSlots, [.topOuter, .topInner, .bottomInner, .bottomOuter])
    config = config
      .updating(slot: .topOuter, to: .spotlight)
      .updating(slot: .bottomOuter, to: .disconnect)
      .updating(slot: .topInner, to: .none)
      .updating(slot: .bottomInner, to: .none)
    XCTAssertTrue(config.hasAnyVisibleSlot)
    XCTAssertEqual(config.visibleActiveSlots, [.topOuter, .bottomOuter])

    // Switch back to 2-slot: inner slots are both `.none`, so hidden outer slots do NOT count as visible.
    let backToTwo = config.updating(slotCount: .two)
    XCTAssertEqual(backToTwo.topOuterSlot, .spotlight)
    XCTAssertEqual(backToTwo.bottomOuterSlot, .disconnect)
    XCTAssertFalse(backToTwo.hasAnyVisibleSlot)
    XCTAssertTrue(backToTwo.visibleActiveSlots.isEmpty)

    // Switch back to 4-slot: outer customizations are preserved intact.
    let backToFour = backToTwo.updating(slotCount: .four)
    XCTAssertEqual(backToFour.topOuterSlot, .spotlight)
    XCTAssertEqual(backToFour.bottomOuterSlot, .disconnect)
    XCTAssertEqual(backToFour.visibleActiveSlots, [.topOuter, .bottomOuter])

    // 4. Per-host single-slot `updateIslandShortcut` persistence & isolation across upsert and hydration.
    let tempDir = try makeTempDir("island-4slot")
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let (defaults, suite) = try makeIsolatedDefaults("island-4slot")
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = TrustedHostStore(
      service: "com.veil.client.test.island4.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let hostA = TrustedHost(hostKey: "host-4a", name: "Mac Studio", addresses: [HostEndpoint(host: "10.0.1.10")])
    let hostB = TrustedHost(hostKey: "host-4b", name: "MacBook Air", addresses: [HostEndpoint(host: "10.0.1.20")])
    try store.upsert(hostA)
    try store.upsert(hostB)

    let settings = AppSettings(defaults: defaults)
    let fourA = HostIslandShortcuts(slotCount: .four, topSlot: .copy, bottomSlot: .paste, topOuterSlot: .undo, bottomOuterSlot: .appSwitch)
    settings.setIslandShortcuts(fourA, for: hostA.hostKey)
    let replacedA = try XCTUnwrap(settings.updateIslandShortcut(slot: .topOuter, to: .escape, for: hostA.hostKey))
    XCTAssertEqual(replacedA.topOuterSlot, .escape)
    XCTAssertEqual(replacedA.topSlot, .copy)
    XCTAssertEqual(replacedA.bottomSlot, .paste)
    XCTAssertEqual(replacedA.bottomOuterSlot, .appSwitch)
    XCTAssertEqual(settings.islandShortcuts(for: hostB.hostKey), .default)

    try store.updateIslandShortcuts(hostKey: hostA.hostKey, shortcuts: replacedA)
    // Reconnect upsert with nil slot fields must keep all 5 fields intact.
    try store.upsert(TrustedHost(hostKey: hostA.hostKey, name: "Mac Studio", addresses: [HostEndpoint(host: "10.0.1.11")]))

    let reloadedHostA = try XCTUnwrap(store.host(forKey: hostA.hostKey))
    XCTAssertEqual(reloadedHostA.islandSlotCount, .four)
    XCTAssertEqual(reloadedHostA.islandTopOuterSlot, .escape)
    XCTAssertEqual(reloadedHostA.islandBottomOuterSlot, .appSwitch)
    XCTAssertEqual(reloadedHostA.resolvedIslandShortcuts, replacedA)

    let (freshDefaults, freshSuite) = try makeIsolatedDefaults("island-4slot-hydrate")
    defer { freshDefaults.removePersistentDomain(forName: freshSuite) }
    let hydrated = AppSettings(defaults: freshDefaults)
    hydrated.hydrateDeviceSettings(from: store.all())
    XCTAssertEqual(hydrated.islandShortcuts(for: hostA.hostKey), replacedA)
    XCTAssertEqual(hydrated.islandShortcuts(for: hostB.hostKey), .default)
  }

  func testDynamicIslandFourSlotGeometryZeroOverlapFlipStabilityAndHitTesting() throws {
    struct FourSlotDeviceSpec {
      let name: String
      let size: CGSize
      let cutoutInset: CGFloat
      let safeBottom: CGFloat
      let expectedDiameter: CGFloat
      let expectedTopOuterMinY: CGFloat
      let expectedTopInnerMinY: CGFloat
      let expectedBottomInnerMinY: CGFloat
      let expectedBottomOuterMinY: CGFloat
    }

    let devices: [FourSlotDeviceSpec] = [
      FourSlotDeviceSpec(
        name: "iPhone mini / X (375pt)",
        size: CGSize(width: 812, height: 375),
        cutoutInset: 44,
        safeBottom: 21,
        expectedDiameter: 38,
        expectedTopOuterMinY: 30.5,
        expectedTopInnerMinY: 76.5,
        expectedBottomInnerMinY: 260.5,
        expectedBottomOuterMinY: 306.5
      ),
      FourSlotDeviceSpec(
        name: "iPhone 15 / 16 Pro (393pt)",
        size: CGSize(width: 852, height: 393),
        cutoutInset: 59,
        safeBottom: 21,
        expectedDiameter: 40,
        expectedTopOuterMinY: 35.5,
        expectedTopInnerMinY: 83.5,
        expectedBottomInnerMinY: 269.5,
        expectedBottomOuterMinY: 317.5
      ),
      FourSlotDeviceSpec(
        name: "iPhone 17 / 17 Pro (402pt)",
        size: CGSize(width: 874, height: 402),
        cutoutInset: 62,
        safeBottom: 20,
        expectedDiameter: 40,
        expectedTopOuterMinY: 40.0,
        expectedTopInnerMinY: 88.0,
        expectedBottomInnerMinY: 274.0,
        expectedBottomOuterMinY: 322.0
      ),
      FourSlotDeviceSpec(
        name: "Future Deep-Island (410pt)",
        size: CGSize(width: 900, height: 410),
        cutoutInset: 70,
        safeBottom: 21,
        expectedDiameter: 40,
        expectedTopOuterMinY: 44.0,
        expectedTopInnerMinY: 92.0,
        expectedBottomInnerMinY: 278.0,
        expectedBottomOuterMinY: 326.0
      ),
      FourSlotDeviceSpec(
        name: "iPhone 15 Pro Max / 16 Plus (430pt)",
        size: CGSize(width: 932, height: 430),
        cutoutInset: 59,
        safeBottom: 21,
        expectedDiameter: 42,
        expectedTopOuterMinY: 50.0,
        expectedTopInnerMinY: 100.0,
        expectedBottomInnerMinY: 288.0,
        expectedBottomOuterMinY: 338.0
      ),
      FourSlotDeviceSpec(
        name: "iPhone 16 / 17 Pro Max (440pt)",
        size: CGSize(width: 956, height: 440),
        cutoutInset: 62,
        safeBottom: 20,
        expectedDiameter: 42,
        expectedTopOuterMinY: 55.0,
        expectedTopInnerMinY: 105.0,
        expectedBottomInnerMinY: 293.0,
        expectedBottomOuterMinY: 343.0
      ),
    ]

    for device in devices {
      let midY = device.size.height * 0.5
      let leftGeo = try XCTUnwrap(
        LandscapeIslandShortcutGeometry.resolve(
          screenSize: device.size,
          leadingCutoutInset: device.cutoutInset,
          trailingCutoutInset: 0
        )
      )
      let rightGeo = try XCTUnwrap(
        LandscapeIslandShortcutGeometry.resolve(
          screenSize: device.size,
          leadingCutoutInset: 0,
          trailingCutoutInset: device.cutoutInset
        )
      )

      // Exact vertical symmetry across 180° rotation for all 4 slots.
      for slot in IslandShortcutSlot.allCases {
        XCTAssertEqual(leftGeo.frame(for: slot).minY, rightGeo.frame(for: slot).minY, accuracy: 0.001, "\(device.name) \(slot)")
        XCTAssertEqual(leftGeo.frame(for: slot).maxY, rightGeo.frame(for: slot).maxY, accuracy: 0.001, "\(device.name) \(slot)")
      }

      for (label, geo, isIslandOnRight) in [
        ("\(device.name) [island-left]", leftGeo, false),
        ("\(device.name) [island-right]", rightGeo, true),
      ] {
        XCTAssertEqual(geo.buttonDiameter, device.expectedDiameter, accuracy: 0.001, label)
        XCTAssertEqual(geo.islandEdgeGap, 10, accuracy: 0.001, label)
        XCTAssertEqual(geo.interSlotGap, 8, accuracy: 0.001, label)
        XCTAssertEqual(geo.topOuterSlotFrame.minY, device.expectedTopOuterMinY, accuracy: 0.001, label)
        XCTAssertEqual(geo.topSlotFrame.minY, device.expectedTopInnerMinY, accuracy: 0.001, label)
        XCTAssertEqual(geo.bottomSlotFrame.minY, device.expectedBottomInnerMinY, accuracy: 0.001, label)
        XCTAssertEqual(geo.bottomOuterSlotFrame.minY, device.expectedBottomOuterMinY, accuracy: 0.001, label)

        // Outer corner-safe clearance (>= 24pt from top and bottom edges).
        XCTAssertGreaterThanOrEqual(geo.topOuterSlotFrame.minY, 24, "\(label) topOuter too close to corner")
        XCTAssertLessThanOrEqual(geo.bottomOuterSlotFrame.maxY, device.size.height - 24, "\(label) bottomOuter too close to corner")
        XCTAssertEqual(geo.outerVerticalEdgeInset(for: .four), geo.topOuterSlotFrame.minY, accuracy: 0.001, label)
        XCTAssertEqual(geo.outerVerticalEdgeInset(for: .two), geo.topSlotFrame.minY, accuracy: 0.001, label)

        // Exact cutout midline alignment & zero overlap among ±2pt expanded rects.
        let expectedCenterX: CGFloat = isIslandOnRight
          ? (device.size.width - device.cutoutInset * 0.5)
          : (device.cutoutInset * 0.5)
        let frames = geo.slotFrames(for: .four)
        XCTAssertEqual(frames.count, 4, label)
        for i in 0..<frames.count {
          XCTAssertEqual(frames[i].midX, expectedCenterX, accuracy: 0.001, label)
          for j in (i + 1)..<frames.count {
            XCTAssertFalse(
              frames[i].insetBy(dx: -2, dy: -2).intersects(frames[j].insetBy(dx: -2, dy: -2)),
              "\(label) slots \(i) and \(j) overlapped with ±2pt hit expansion"
            )
          }
        }

        // Physical 126pt Dynamic Island zero overlap.
        let cutoutX: CGFloat = isIslandOnRight ? (device.size.width - device.cutoutInset) : 0
        let islandRect = CGRect(
          x: cutoutX,
          y: midY - LandscapeIslandShortcutGeometry.physicalDynamicIslandSpan * 0.5,
          width: device.cutoutInset,
          height: LandscapeIslandShortcutGeometry.physicalDynamicIslandSpan
        )
        for slotFrame in frames {
          XCTAssertFalse(slotFrame.intersects(islandRect), "\(label) slot overlapped Dynamic Island")
        }

        // Zero overlap with Mac video canvas & right rail (even with ±2pt hit expansion).
        let leadingCutout = isIslandOnRight ? 0 : device.cutoutInset
        let trailingCutout = isIslandOnRight ? device.cutoutInset : 0
        let safeAreaFrame = CGRect(
          x: leadingCutout,
          y: 0,
          width: device.size.width - leadingCutout - trailingCutout,
          height: device.size.height - device.safeBottom
        )
        let videoFrame = ViewportInputCoordinateMapper.videoContainerFrame(
          in: CGRect(origin: .zero, size: device.size),
          safeAreaLayoutFrame: safeAreaFrame,
          reservedBottomHeight: 0,
          enforceLandscapeSideMargin: true,
          leadingReservedSideWidth: SessionBottomBarLayout.landscapeSideReservedWidth(forCutoutInset: leadingCutout),
          trailingReservedSideWidth: SessionBottomBarLayout.landscapeTrailingReservedWidth(
            forTrailingCutoutInset: trailingCutout,
            screenHeight: device.size.height
          )
        )
        for slotFrame in frames {
          XCTAssertFalse(slotFrame.insetBy(dx: -2, dy: -2).intersects(videoFrame), "\(label) slot overlapped video canvas")
        }
        for showsTouchBar in [false, true] {
          let rail = SessionBottomBarLayout.rightRailGeometry(
            screenHeight: device.size.height,
            showsTouchBar: showsTouchBar,
            trailingCutoutInset: trailingCutout
          )
          for railRect in rail.interactiveGroupRects(inScreenWidth: device.size.width) {
            for slotFrame in frames {
              XCTAssertFalse(
                railRect.insetBy(dx: -2, dy: -2).intersects(slotFrame.insetBy(dx: -2, dy: -2)),
                "\(label) slot overlapped right rail"
              )
            }
          }
        }
      }
    }

    // PassthroughHUDWindow hit-testing in 4-slot mode.
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let size = CGSize(width: 874, height: 402)
    let hudWindow = PassthroughHUDWindow(windowScene: scene)
    hudWindow.bounds = CGRect(origin: .zero, size: size)
    let rootVC = UIViewController()
    rootVC.view.frame = CGRect(origin: .zero, size: size)
    hudWindow.rootViewController = rootVC
    hudWindow.isHUDInteractive = true
    hudWindow.isHidden = false
    defer { hudWindow.isHidden = true }

    let geo = try XCTUnwrap(LandscapeIslandShortcutGeometry.resolve(screenSize: size, leadingCutoutInset: 0, trailingCutoutInset: 62))
    let centers = IslandShortcutSlot.allCases.map { slot in
      (slot, CGPoint(x: geo.frame(for: slot).midX, y: geo.frame(for: slot).midY))
    }

    let allFour = HostIslandShortcuts(slotCount: .four)
    hudWindow.interactiveRectsInWindow = SessionBottomBarLayout.fallbackInteractiveRects(
      screenSize: size,
      safeAreaBottom: 20,
      showsTouchBar: false,
      leadingCutoutInset: 0,
      trailingCutoutInset: 62,
      isDrawerPresented: false,
      islandShortcuts: allFour
    )
    for (slot, pt) in centers {
      XCTAssertNotNil(hudWindow.hitTest(pt, with: nil), "4-slot \(slot) must hit-test")
    }

    // Hiding a single slot clears only that slot's hit area.
    let hideTopOuterAndBottomInner = allFour
      .updating(slot: .topOuter, to: .none)
      .updating(slot: .bottomInner, to: .none)
    hudWindow.interactiveRectsInWindow = SessionBottomBarLayout.fallbackInteractiveRects(
      screenSize: size,
      safeAreaBottom: 20,
      showsTouchBar: false,
      leadingCutoutInset: 0,
      trailingCutoutInset: 62,
      isDrawerPresented: false,
      islandShortcuts: hideTopOuterAndBottomInner
    )
    for (slot, pt) in centers {
      if slot == .topOuter || slot == .bottomInner {
        XCTAssertNil(hudWindow.hitTest(pt, with: nil), "Hidden \(slot) must pass through")
      } else {
        XCTAssertNotNil(hudWindow.hitTest(pt, with: nil), "Visible \(slot) must hit-test")
      }
    }

    // Drawer open and external display trackpad mode remove all 4 hit areas.
    for (isDrawer, isExternal) in [(true, false), (false, true)] {
      hudWindow.interactiveRectsInWindow = SessionBottomBarLayout.fallbackInteractiveRects(
        screenSize: size,
        safeAreaBottom: 20,
        showsTouchBar: true,
        leadingCutoutInset: 0,
        trailingCutoutInset: 62,
        isDrawerPresented: isDrawer,
        islandShortcuts: allFour,
        isExternalDisplayTrackpadMode: isExternal
      )
      for (slot, pt) in centers {
        XCTAssertNil(hudWindow.hitTest(pt, with: nil), "\(slot) must pass through when drawer=\(isDrawer) external=\(isExternal)")
      }
    }
  }

  func testIslandShortcutLongPressMenuAndControlBehavior() throws {
    // 1. Menu title, pure-text 12 items, order, and single checkmark state across 2-slot & 4-slot modes.
    let expectedTitles: [(IslandShortcutSlotCount, IslandShortcutSlot, String)] = [
      (.two, .topInner, "岛上方"),
      (.two, .bottomInner, "岛下方"),
      (.four, .topOuter, "岛上方 · 外侧"),
      (.four, .topInner, "岛上方 · 贴岛"),
      (.four, .bottomInner, "岛下方 · 贴岛"),
      (.four, .bottomOuter, "岛下方 · 外侧"),
    ]

    for (count, slot, expectedMenuTitle) in expectedTitles {
      let current: IslandShortcutAction = .spotlight
      let menu = IslandShortcutMenuBuilder.buildMenu(slot: slot, slotCount: count, currentAction: current) { _ in }
      XCTAssertEqual(menu.title, expectedMenuTitle)
      XCTAssertEqual(menu.children.count, 2)
      let sections = menu.children.compactMap { $0 as? UIMenu }
      XCTAssertEqual(sections.count, 2)
      XCTAssertTrue(sections[0].options.contains(.displayInline))
      XCTAssertTrue(sections[1].options.contains(.displayInline))
      XCTAssertTrue(sections[1].options.contains(.singleSelection))
      let customActions = sections[0].children.compactMap { $0 as? UIAction }
      XCTAssertEqual(customActions.map(\.title), ["自定义快捷键…"])
      XCTAssertNil(customActions[0].image)
      XCTAssertEqual(customActions[0].state, .off)
      let actions = sections[1].children.compactMap { $0 as? UIAction }
      XCTAssertEqual(actions.count, IslandShortcutAction.allCases.count)
      for (uiAction, expectedAction) in zip(actions, IslandShortcutAction.allCases) {
        XCTAssertEqual(uiAction.title, expectedAction.title)
        XCTAssertNil(uiAction.image, "Menu items must stay pure text without pictorial icons")
        XCTAssertEqual(uiAction.state, expectedAction == current ? .on : .off)
      }
    }

    // 2. NativeIslandShortcutControl zero-delay tap, menu selection persistence, haptic, and detached cleanup.
    let tempDir = try makeTempDir("island-control")
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let (defaults, suite) = try makeIsolatedDefaults("island-control")
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = TrustedHostStore(
      service: "com.veil.client.test.islandctrl.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let hostKey = "host-ctrl-key"
    try store.upsert(TrustedHost(hostKey: hostKey, name: "Studio", addresses: [HostEndpoint(host: "10.0.0.9")]))
    let settings = AppSettings(defaults: defaults)
    settings.setIslandShortcuts(HostIslandShortcuts(slotCount: .four), for: hostKey)

    let previousOnImpact = HapticFeedback.shared.onImpact
    var recordedImpacts: [HapticFeedback.Weight] = []
    HapticFeedback.shared.onImpact = { recordedImpacts.append($0) }
    defer { HapticFeedback.shared.onImpact = previousOnImpact }

    var primaryTapCount = 0
    var highlightEvents: [Bool] = []
    var menuPresentCount = 0
    var menuEndCount = 0

    let control = NativeIslandShortcutControl(type: .custom)
    control.configure(
      slot: .bottomOuter,
      slotCount: .four,
      action: .appSwitch,
      isLongPressMenuEnabled: true,
      onPrimaryTap: { primaryTapCount += 1 },
      onSelectAction: { newAction in
        HapticFeedback.shared.impact(.light)
        if let updated = settings.updateIslandShortcut(slot: .bottomOuter, to: newAction, for: hostKey) {
          try? store.updateIslandShortcuts(hostKey: hostKey, shortcuts: updated)
        }
      },
      onHighlightChanged: { highlightEvents.append($0) },
      onMenuWillPresent: { menuPresentCount += 1 },
      onMenuDidEnd: { menuEndCount += 1 }
    )

    XCTAssertFalse(control.showsMenuAsPrimaryAction)
    XCTAssertEqual(control.preferredMenuElementOrder, .fixed)
    XCTAssertTrue(control.isContextMenuInteractionEnabled)
    XCTAssertEqual(control.accessibilityIdentifier, IslandShortcutSlot.bottomOuter.buttonAccessibilityIdentifier)

    // Immediate primary tap fires without long-press delay.
    control.sendActions(for: .touchUpInside)
    XCTAssertEqual(primaryTapCount, 1)

    // Selecting a UIAction from the menu updates AppSettings + TrustedHostStore + triggers light haptic.
    let undoMenuItem = try XCTUnwrap(
      control.menu.map(IslandShortcutMenuBuilder.flattenedActions(in:))?.first { $0.title == IslandShortcutAction.undo.title }
    )
    let performSelector = NSSelectorFromString("performWithSender:target:")
    XCTAssertTrue(undoMenuItem.responds(to: performSelector))
    _ = undoMenuItem.perform(performSelector, with: control, with: nil)
    XCTAssertEqual(settings.islandShortcuts(for: hostKey).bottomOuterSlot, .undo)
    XCTAssertEqual(store.host(forKey: hostKey)?.resolvedIslandShortcuts.bottomOuterSlot, .undo)
    XCTAssertEqual(recordedImpacts.last, .light)

    // Highlight transitions propagate cleanly and detaching resets presentation state.
    control.isHighlighted = true
    control.isHighlighted = false
    XCTAssertEqual(highlightEvents.suffix(2), [true, false])
    XCTAssertEqual(menuPresentCount, 0)
    control.didMoveToWindow()
    XCTAssertEqual(menuEndCount, 0)
    XCTAssertFalse(control.isMenuPresented)
  }

  @MainActor
  func testRealDeviceAsymmetricCutoutSkewMenuStabilityAndHUDAlphaRecovery() throws {
    // 1. Asymmetric real-hardware safe areas resolve cleanly and tolerate transient orientation/inset skew.
    XCTAssertEqual(
      SessionSafeAreaMetrics.landscapeCutoutSide(interfaceOrientation: .landscapeRight, safeAreaLeading: 62, safeAreaTrailing: 0),
      .leading
    )
    XCTAssertEqual(
      SessionSafeAreaMetrics.landscapeCutoutSide(interfaceOrientation: .landscapeLeft, safeAreaLeading: 0, safeAreaTrailing: 62),
      .trailing
    )
    // Transient skew during 180-degree flip must fall back to the non-zero physical cutout side instead of `.none`.
    XCTAssertEqual(
      SessionSafeAreaMetrics.landscapeCutoutSide(interfaceOrientation: .landscapeLeft, safeAreaLeading: 62, safeAreaTrailing: 0),
      .leading
    )
    XCTAssertEqual(
      SessionSafeAreaMetrics.landscapeCutoutSide(interfaceOrientation: .landscapeRight, safeAreaLeading: 0, safeAreaTrailing: 62),
      .trailing
    )
    let skewedCutout = SessionSafeAreaMetrics.effectiveLandscapeCutoutInsets(
      interfaceOrientation: .landscapeLeft,
      safeAreaLeading: 62,
      safeAreaTrailing: 0
    )
    XCTAssertEqual(skewedCutout.leading, 62, accuracy: 0.001)
    XCTAssertEqual(skewedCutout.trailing, 0, accuracy: 0.001)
    XCTAssertNotNil(
      LandscapeIslandShortcutGeometry.resolve(
        screenSize: CGSize(width: 874, height: 402),
        leadingCutoutInset: skewedCutout.leading,
        trailingCutoutInset: skewedCutout.trailing,
        isPad: false,
        isExternalDisplayTrackpadMode: false
      )
    )
    // iPad zero insets still return `.none`.
    XCTAssertEqual(
      SessionSafeAreaMetrics.landscapeCutoutSide(interfaceOrientation: .landscapeRight, safeAreaLeading: 0, safeAreaTrailing: 0),
      .none
    )

    // 2. NativeIslandShortcutControl preserves identical UIMenu identity across redundant SwiftUI updateUIView calls
    //    and only rebuilds when slot/slotCount/action changes.
    let control = NativeIslandShortcutControl(type: .custom)
    control.configure(
      slot: .topInner,
      slotCount: .two,
      action: .copy,
      isLongPressMenuEnabled: true,
      onPrimaryTap: {},
      onSelectAction: { _ in },
      onHighlightChanged: { _ in },
      onMenuWillPresent: {},
      onMenuDidEnd: {}
    )
    let initialMenu = try XCTUnwrap(control.menu)
    control.configure(
      slot: .topInner,
      slotCount: .two,
      action: .copy,
      isLongPressMenuEnabled: true,
      onPrimaryTap: {},
      onSelectAction: { _ in },
      onHighlightChanged: { _ in },
      onMenuWillPresent: {},
      onMenuDidEnd: {}
    )
    XCTAssertTrue(control.menu === initialMenu, "Unchanged config must not churn UIButton.menu")
    control.configure(
      slot: .topInner,
      slotCount: .two,
      action: .paste,
      isLongPressMenuEnabled: true,
      onPrimaryTap: {},
      onSelectAction: { _ in },
      onHighlightChanged: { _ in },
      onMenuWillPresent: {},
      onMenuDidEnd: {}
    )
    XCTAssertFalse(control.menu === initialMenu, "Action change must rebuild UIButton.menu")

    // 3. SessionHUDOverlayWindowController filters HUD windows and recovers alpha cleanly across hide/restore.
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let hudController = SessionHUDOverlayWindowController()
    defer { hudController.teardown() }

    hudController.update(
      in: scene,
      isVisible: true,
      hasActivePopover: false,
      interactiveRects: [CGRect(x: 11, y: 80, width: 40, height: 40)]
    ) {
      Color.clear
    }
    XCTAssertNotNil(hudController.window)
    XCTAssertFalse(SessionSafeAreaMetrics.primaryApplicationWindows(in: scene).contains { $0 is PassthroughHUDWindow })

    hudController.setDockFadeAlpha(0.0, animated: false)
    XCTAssertEqual(hudController.window?.rootViewController?.view.alpha ?? -1, 0.0, accuracy: 0.01)

    hudController.update(in: scene, isVisible: false, hasActivePopover: false, interactiveRects: []) {
      Color.clear
    }
    XCTAssertNil(hudController.window)

    hudController.update(
      in: scene,
      isVisible: true,
      hasActivePopover: false,
      interactiveRects: [CGRect(x: 11, y: 80, width: 40, height: 40)]
    ) {
      Color.clear
    }
    XCTAssertEqual(hudController.window?.rootViewController?.view.alpha ?? -1, 1.0, accuracy: 0.01)
  }

  // MARK: - 1B. Item 118: Dynamic Island Diagram & Custom Shortcuts

  func testCustomMacShortcutModifierOrderKeyLabelsAndProtocolKeysymMapping() {
    // 1. Canonical Apple HIG modifier order (⌃⌥⇧⌘) regardless of insertion order.
    var mods: CustomShortcutModifiers = []
    mods.insert(.command)
    mods.insert(.shift)
    mods.insert(.control)
    mods.insert(.option)
    XCTAssertEqual(mods.count, 4)
    XCTAssertEqual(mods.symbolPrefix, "⌃⌥⇧⌘")
    XCTAssertEqual(mods.keysyms, [Keysym.controlLeft, Keysym.optionLeft, Keysym.shiftLeft, Keysym.commandLeft])

    let emptyMods: CustomShortcutModifiers = []
    XCTAssertEqual(emptyMods.count, 0)
    XCTAssertEqual(emptyMods.symbolPrefix, "")
    XCTAssertTrue(emptyMods.keysyms.isEmpty)

    let zeroModF11 = CustomMacShortcut(modifiers: [], key: .f11, customName: "   ")
    XCTAssertEqual(zeroModF11.keycapLabel, "F11")
    XCTAssertEqual(zeroModF11.displayTitle, "F11")
    XCTAssertEqual(zeroModF11.shortName, "F11")
    XCTAssertEqual(zeroModF11.protocolKeyCombo.modifiers, [])
    XCTAssertEqual(zeroModF11.protocolKeyCombo.keysym, Keysym.f11)

    let cmdW = CustomMacShortcut(modifiers: [.command], key: .w, customName: "  关闭标签页  ")
    XCTAssertEqual(cmdW.normalizedCustomName, "关闭标签页")
    XCTAssertEqual(cmdW.keycapLabel, "⌘W")
    XCTAssertEqual(cmdW.displayTitle, "关闭标签页 (⌘W)")
    XCTAssertEqual(cmdW.shortName, "关闭标签页")

    let optShiftCmdV = CustomMacShortcut(modifiers: [.command, .shift, .option], key: .v)
    XCTAssertEqual(optShiftCmdV.keycapLabel, "⌥⇧⌘V")
    XCTAssertEqual(optShiftCmdV.protocolKeyCombo.modifiers, [Keysym.optionLeft, Keysym.shiftLeft, Keysym.commandLeft])
    XCTAssertEqual(optShiftCmdV.protocolKeyCombo.keysym, UInt32(UnicodeScalar("v").value))

    let ctrlOptCmdK = CustomMacShortcut(modifiers: [.command, .option, .control], key: .k)
    XCTAssertEqual(ctrlOptCmdK.keycapLabel, "⌃⌥⌘K")

    let allModsF12 = CustomMacShortcut(modifiers: [.shift, .command, .control, .option], key: .f12, customName: "全修饰测试")
    XCTAssertEqual(allModsF12.keycapLabel, "⌃⌥⇧⌘F12")
    XCTAssertEqual(allModsF12.displayTitle, "全修饰测试 (⌃⌥⇧⌘F12)")
    XCTAssertEqual(allModsF12.shortName, "全修饰测试")

    // 2. Verify all 73 keys map cleanly to exact Vendor/PinnaceProtocol X11 keysyms.
    XCTAssertEqual(CustomShortcutKey.allCases.count, 73)
    XCTAssertEqual(CustomShortcutKeyCategory.letters.keys.count, 26)
    XCTAssertEqual(CustomShortcutKeyCategory.digits.keys.count, 10)
    XCTAssertEqual(CustomShortcutKeyCategory.editingAndNavigation.keys.count, 14)
    XCTAssertEqual(CustomShortcutKeyCategory.symbols.keys.count, 11)
    XCTAssertEqual(CustomShortcutKeyCategory.functionKeys.keys.count, 12)

    let letters = CustomShortcutKeyCategory.letters.keys
    for (idx, letter) in letters.enumerated() {
      let expectedScalar = UInt32(UnicodeScalar("a").value) + UInt32(idx)
      XCTAssertEqual(letter.keysym, expectedScalar, "Letter \(letter) must map to lowercase ASCII keysym")
      XCTAssertEqual(letter.keycapSymbol, String(UnicodeScalar(expectedScalar)!).uppercased())
    }

    let digits = CustomShortcutKeyCategory.digits.keys
    for (idx, digit) in digits.enumerated() {
      let expectedScalar = UInt32(UnicodeScalar("0").value) + UInt32(idx)
      XCTAssertEqual(digit.keysym, expectedScalar, "Digit \(digit) must map to ASCII scalar")
      XCTAssertEqual(digit.keycapSymbol, "\(idx)")
    }

    let expectedSpecial: [(CustomShortcutKey, String, UInt32)] = [
      (.returnKey, "↩", Keysym.returnKey),
      (.tab, "⇥", Keysym.tab),
      (.space, "␣", UInt32(UnicodeScalar(" ").value)),
      (.backspace, "⌫", Keysym.backSpace),
      (.forwardDelete, "⌦", Keysym.delete),
      (.escape, "Esc", Keysym.escape),
      (.up, "↑", Keysym.up),
      (.down, "↓", Keysym.down),
      (.left, "←", Keysym.left),
      (.right, "→", Keysym.right),
      (.home, "↖", Keysym.home),
      (.end, "↘", Keysym.end),
      (.pageUp, "⇞", Keysym.pageUp),
      (.pageDown, "⇟", Keysym.pageDown),
      (.minus, "-", UInt32(UnicodeScalar("-").value)),
      (.equal, "=", UInt32(UnicodeScalar("=").value)),
      (.leftBracket, "[", UInt32(UnicodeScalar("[").value)),
      (.rightBracket, "]", UInt32(UnicodeScalar("]").value)),
      (.backslash, "\\", UInt32(UnicodeScalar("\\").value)),
      (.semicolon, ";", UInt32(UnicodeScalar(";").value)),
      (.quote, "'", UInt32(UnicodeScalar("'").value)),
      (.comma, ",", UInt32(UnicodeScalar(",").value)),
      (.period, ".", UInt32(UnicodeScalar(".").value)),
      (.slash, "/", UInt32(UnicodeScalar("/").value)),
      (.grave, "`", UInt32(UnicodeScalar("`").value)),
      (.f1, "F1", Keysym.f1),
      (.f2, "F2", Keysym.f2),
      (.f3, "F3", Keysym.f3),
      (.f4, "F4", Keysym.f4),
      (.f5, "F5", Keysym.f5),
      (.f6, "F6", Keysym.f6),
      (.f7, "F7", Keysym.f7),
      (.f8, "F8", Keysym.f8),
      (.f9, "F9", Keysym.f9),
      (.f10, "F10", Keysym.f10),
      (.f11, "F11", Keysym.f11),
      (.f12, "F12", Keysym.f12),
    ]
    for (key, symbol, expectedKeysym) in expectedSpecial {
      XCTAssertEqual(key.keycapSymbol, symbol, "Keycap mismatch for \(key)")
      XCTAssertEqual(key.keysym, expectedKeysym, "Keysym mismatch for \(key)")
    }
  }

  func testIslandShortcutActionLegacyStringDecodingCustomRoundTripAndOuterSlotPreservation() throws {
    // 1. All 12 legacy plain string JSON values decode & encode losslessly.
    let expectedLegacyStrings: [(String, IslandShortcutAction)] = [
      ("none", .none),
      ("copy", .copy),
      ("paste", .paste),
      ("undo", .undo),
      ("appSwitch", .appSwitch),
      ("spotlight", .spotlight),
      ("screenshot", .screenshot),
      ("escape", .escape),
      ("keyboard", .keyboard),
      ("appLibrary", .appLibrary),
      ("toggleHostMute", .toggleHostMute),
      ("disconnect", .disconnect),
    ]
    XCTAssertEqual(expectedLegacyStrings.count, IslandShortcutAction.presetCases.count)
    for (raw, expected) in expectedLegacyStrings {
      let decoded = try JSONDecoder().decode(IslandShortcutAction.self, from: Data("\"\(raw)\"".utf8))
      XCTAssertEqual(decoded, expected)
      let reencoded = try JSONEncoder().encode(decoded)
      XCTAssertEqual(String(data: reencoded, encoding: .utf8), "\"\(raw)\"")
    }

    // 2. Round-trip .custom shortcuts in HostIslandShortcuts, AppSettings, and TrustedHostStore.
    let customTopOuter = IslandShortcutAction.custom(
      CustomMacShortcut(modifiers: [.command, .shift], key: .v, customName: "纯文本粘贴")
    )
    let customBottomOuter = IslandShortcutAction.custom(
      CustomMacShortcut(modifiers: [], key: .f11, customName: "显示桌面")
    )
    let customInner = IslandShortcutAction.custom(
      CustomMacShortcut(modifiers: [.control, .option, .shift, .command], key: .k, customName: "")
    )
    let fourConfig = HostIslandShortcuts(
      slotCount: .four,
      topSlot: customInner,
      bottomSlot: .paste,
      topOuterSlot: customTopOuter,
      bottomOuterSlot: customBottomOuter
    )
    let encodedConfig = try JSONEncoder().encode(fourConfig)
    let decodedConfig = try JSONDecoder().decode(HostIslandShortcuts.self, from: encodedConfig)
    XCTAssertEqual(decodedConfig, fourConfig)

    // 3. 2 <-> 4 toggle preserves outer custom shortcuts intact.
    let collapsedToTwo = decodedConfig.updating(slotCount: .two)
    XCTAssertEqual(collapsedToTwo.activeSlots, [.topInner, .bottomInner])
    XCTAssertEqual(collapsedToTwo.topOuterSlot, customTopOuter)
    XCTAssertEqual(collapsedToTwo.bottomOuterSlot, customBottomOuter)
    let expandedBackToFour = collapsedToTwo.updating(slotCount: .four)
    XCTAssertEqual(expandedBackToFour.topOuterSlot, customTopOuter)
    XCTAssertEqual(expandedBackToFour.bottomOuterSlot, customBottomOuter)
    XCTAssertEqual(expandedBackToFour.topSlot, customInner)

    // 4. Per-host persistence across AppSettings, TrustedHostStore upsert, and fresh hydration.
    let tempDir = try makeTempDir("island-custom-rt")
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let (defaults, suite) = try makeIsolatedDefaults("island-custom-rt")
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = TrustedHostStore(
      service: "com.veil.client.test.islandcustom.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let hostA = TrustedHost(hostKey: "custom-a", name: "MacBook Pro", addresses: [HostEndpoint(host: "10.0.1.1")])
    let hostB = TrustedHost(hostKey: "custom-b", name: "Mac mini", addresses: [HostEndpoint(host: "10.0.1.2")])
    try store.upsert(hostA)
    try store.upsert(hostB)

    let settings = AppSettings(defaults: defaults)
    settings.setIslandShortcuts(expandedBackToFour, for: hostA.hostKey)
    try store.updateIslandShortcuts(hostKey: hostA.hostKey, shortcuts: expandedBackToFour)

    // Reconnect upsert with nil slot fields keeps custom actions intact.
    try store.upsert(TrustedHost(hostKey: hostA.hostKey, name: "MacBook Pro", addresses: [HostEndpoint(host: "10.0.1.9")]))
    let reloadedHostA = try XCTUnwrap(store.host(forKey: hostA.hostKey))
    XCTAssertEqual(reloadedHostA.resolvedIslandShortcuts, expandedBackToFour)
    XCTAssertEqual(store.host(forKey: hostB.hostKey)?.resolvedIslandShortcuts, .default)

    let reloadedSettings = AppSettings(defaults: defaults)
    XCTAssertEqual(reloadedSettings.islandShortcuts(for: hostA.hostKey), expandedBackToFour)
    XCTAssertEqual(reloadedSettings.islandShortcuts(for: hostB.hostKey), .default)

    let (freshDefaults, freshSuite) = try makeIsolatedDefaults("island-custom-hydrate")
    defer { freshDefaults.removePersistentDomain(forName: freshSuite) }
    let hydrated = AppSettings(defaults: freshDefaults)
    hydrated.hydrateDeviceSettings(from: store.all())
    XCTAssertEqual(hydrated.islandShortcuts(for: hostA.hostKey), expandedBackToFour)
    XCTAssertEqual(hydrated.islandShortcuts(for: hostB.hostKey), .default)
  }

  func testCustomLongKeycapTypographyTiersAcrossButtonDiameters() {
    let samples: [IslandShortcutAction] = [
      .custom(CustomMacShortcut(modifiers: [], key: .a)),                              // 1 char: A
      .custom(CustomMacShortcut(modifiers: [.command], key: .w)),                      // 2 char: ⌘W
      .custom(CustomMacShortcut(modifiers: [.option], key: .space)),                   // 2 char: ⌥␣
      .custom(CustomMacShortcut(modifiers: [.shift, .command], key: .v)),              // 3 char: ⇧⌘V
      .custom(CustomMacShortcut(modifiers: [], key: .f11)),                            // 3 char: F11
      .custom(CustomMacShortcut(modifiers: [.control, .option, .command], key: .k)),   // 4 char: ⌃⌥⌘K
      .custom(CustomMacShortcut(modifiers: [.control, .option, .shift, .command], key: .k)),   // 5 char: ⌃⌥⇧⌘K
      .custom(CustomMacShortcut(modifiers: [.shift, .command], key: .f12)),            // 5 char: ⇧⌘F12
      .custom(CustomMacShortcut(modifiers: [.control, .option, .shift, .command], key: .f12)), // 7 char: ⌃⌥⇧⌘F12
    ]

    for diameter in [CGFloat(38), CGFloat(40), CGFloat(42)] {
      let resolved = samples.map {
        LandscapeIslandShortcutButtonPresentation.resolve(for: $0, diameter: diameter, muteHostAudio: true)
      }
      for p in resolved {
        XCTAssertFalse(p.label.isEmpty)
        XCTAssertFalse(p.usesPictorialSymbol)
        XCTAssertEqual(p.minimumScaleFactor, 0.62, accuracy: 0.001)
      }
      // Verify monotonic down-tiering: 2-char > 3-char > 4-char > 5+-char.
      let size2 = resolved[1].fontSize
      let size3 = resolved[3].fontSize
      let size4 = resolved[5].fontSize
      let size5 = resolved[6].fontSize
      let size7 = resolved[8].fontSize
      XCTAssertGreaterThan(size2, size3, "diameter \(diameter)")
      XCTAssertGreaterThan(size3, size4, "diameter \(diameter)")
      XCTAssertGreaterThan(size4, size5, "diameter \(diameter)")
      XCTAssertEqual(size5, size7, accuracy: 0.001, "diameter \(diameter)")
      XCTAssertEqual(resolved[0].fontSize, size2, accuracy: 0.001)
      XCTAssertEqual(resolved[2].fontSize, size2, accuracy: 0.001)
      XCTAssertEqual(resolved[4].fontSize, size3, accuracy: 0.001)
    }
  }

  func testIslandShortcutMenuBuilderPresetVsCustomSectionsAndCallbacks() throws {
    let performSelector = NSSelectorFromString("performWithSender:target:")

    // 1. Preset active: top inline section has "自定义快捷键…" (.off); preset section has 12 items with active .on.
    var presetEditorRequested = 0
    var presetSelected: IslandShortcutAction?
    let presetMenu = IslandShortcutMenuBuilder.buildMenu(
      slot: .topInner,
      slotCount: .two,
      currentAction: .copy,
      onSelect: { presetSelected = $0 },
      onRequestCustomEditor: { presetEditorRequested += 1 }
    )
    let presetSections = presetMenu.children.compactMap { $0 as? UIMenu }
    XCTAssertEqual(presetSections.count, 2)
    let topPresetActions = presetSections[0].children.compactMap { $0 as? UIAction }
    XCTAssertEqual(topPresetActions.count, 1)
    XCTAssertEqual(topPresetActions[0].title, "自定义快捷键…")
    XCTAssertEqual(topPresetActions[0].state, .off)
    _ = topPresetActions[0].perform(performSelector, with: nil, with: nil)
    XCTAssertEqual(presetEditorRequested, 1)

    let bottomPresetActions = presetSections[1].children.compactMap { $0 as? UIAction }
    XCTAssertEqual(bottomPresetActions.count, 12)
    XCTAssertEqual(bottomPresetActions.filter { $0.state == .on }.map(\.title), [IslandShortcutAction.copy.title])
    _ = bottomPresetActions.first { $0.title == IslandShortcutAction.paste.title }?.perform(performSelector, with: nil, with: nil)
    XCTAssertEqual(presetSelected, .paste)

    // 2. Custom active: top section shows checked custom item + "编辑自定义快捷键…"; all 12 presets are .off.
    let custom = CustomMacShortcut(modifiers: [.command], key: .w, customName: "关闭标签页")
    var customEditorRequested = 0
    var customReSelected: IslandShortcutAction?
    let customMenu = IslandShortcutMenuBuilder.buildMenu(
      slot: .topOuter,
      slotCount: .four,
      currentAction: .custom(custom),
      onSelect: { customReSelected = $0 },
      onRequestCustomEditor: { customEditorRequested += 1 }
    )
    let customSections = customMenu.children.compactMap { $0 as? UIMenu }
    XCTAssertEqual(customSections.count, 2)
    let topCustomActions = customSections[0].children.compactMap { $0 as? UIAction }
    XCTAssertEqual(topCustomActions.count, 2)
    XCTAssertEqual(topCustomActions[0].title, "关闭标签页 (⌘W)")
    XCTAssertEqual(topCustomActions[0].state, .on)
    XCTAssertEqual(topCustomActions[1].title, "编辑自定义快捷键…")
    XCTAssertEqual(topCustomActions[1].state, .off)
    _ = topCustomActions[0].perform(performSelector, with: nil, with: nil)
    XCTAssertEqual(customReSelected, .custom(custom))
    _ = topCustomActions[1].perform(performSelector, with: nil, with: nil)
    XCTAssertEqual(customEditorRequested, 1)

    let bottomAllPresetsOff = customSections[1].children.compactMap { $0 as? UIAction }
    XCTAssertEqual(bottomAllPresetsOff.count, 12)
    XCTAssertTrue(bottomAllPresetsOff.allSatisfy { $0.state == .off })

    // 3. NativeIslandShortcutControl forwards custom editor callback cleanly.
    var controlEditorCalls = 0
    let control = NativeIslandShortcutControl(type: .custom)
    control.configure(
      slot: .bottomInner,
      slotCount: .two,
      action: .paste,
      isLongPressMenuEnabled: true,
      onPrimaryTap: {},
      onSelectAction: { _ in },
      onRequestCustomEditor: { controlEditorCalls += 1 },
      onHighlightChanged: { _ in },
      onMenuWillPresent: {},
      onMenuDidEnd: {}
    )
    let triggerItem = try XCTUnwrap(
      control.menu.map(IslandShortcutMenuBuilder.flattenedActions(in:))?.first {
        $0.identifier == IslandShortcutMenuBuilder.customEditorActionIdentifier(for: .bottomInner)
      }
    )
    _ = triggerItem.perform(performSelector, with: control, with: nil)
    XCTAssertEqual(controlEditorCalls, 1)
  }

  func testHostEditIslandDiagramModelTwoAndFourSlotOrderingLabelsAndTargets() {
    let customNamed = IslandShortcutAction.custom(
      CustomMacShortcut(modifiers: [.command], key: .w, customName: "关闭标签页")
    )
    let customUnnamed = IslandShortcutAction.custom(
      CustomMacShortcut(modifiers: [.option, .command], key: .left)
    )
    let config = HostIslandShortcuts(
      slotCount: .two,
      topSlot: customNamed,
      bottomSlot: .none,
      topOuterSlot: customUnnamed,
      bottomOuterSlot: .appSwitch
    )

    // 2-slot mode
    let model2 = IslandShortcutDiagramModel.resolve(shortcuts: config, muteHostAudio: true)
    XCTAssertEqual(model2.topSlots.map(\.slot), [.topInner])
    XCTAssertEqual(model2.bottomSlots.map(\.slot), [.bottomInner])
    XCTAssertEqual(model2.orderedActiveSlots.map(\.positionLabel), ["岛上方", "岛下方"])
    XCTAssertEqual(model2.topSlots[0].keycapText, "⌘W")
    XCTAssertEqual(model2.topSlots[0].actionShortName, "关闭标签页")
    XCTAssertTrue(model2.topSlots[0].isCustom)
    XCTAssertFalse(model2.topSlots[0].isNone)
    XCTAssertEqual(model2.bottomSlots[0].keycapText, "无")
    XCTAssertEqual(model2.bottomSlots[0].actionShortName, "不显示")
    XCTAssertTrue(model2.bottomSlots[0].isNone)
    XCTAssertEqual(model2.topSlots[0].accessibilityIdentifier, IslandShortcutSlot.topInner.diagramSlotAccessibilityIdentifier)

    // 4-slot mode
    let model4 = IslandShortcutDiagramModel.resolve(shortcuts: config.updating(slotCount: .four), muteHostAudio: true)
    XCTAssertEqual(model4.topSlots.map(\.slot), [.topOuter, .topInner])
    XCTAssertEqual(model4.bottomSlots.map(\.slot), [.bottomInner, .bottomOuter])
    XCTAssertEqual(
      model4.orderedActiveSlots.map(\.positionLabel),
      ["岛上方 · 外侧", "岛上方 · 贴岛", "岛下方 · 贴岛", "岛下方 · 外侧"]
    )
    XCTAssertEqual(model4.topSlots[0].keycapText, "⌥⌘←")
    XCTAssertEqual(model4.topSlots[0].actionShortName, "⌥⌘←")
    XCTAssertEqual(model4.bottomSlots[1].keycapText, "⌘⇥")
    XCTAssertEqual(model4.bottomSlots[1].actionShortName, "切换应用")

    // Draft prefill check
    let customDraft = IslandShortcutSlotEditorDraft(action: customNamed)
    XCTAssertEqual(customDraft.modifiers, [.command])
    XCTAssertEqual(customDraft.key, .w)
    XCTAssertEqual(customDraft.customName, "关闭标签页")
    XCTAssertEqual(customDraft.customShortcut, customNamed.customShortcut)

    let presetDraft = IslandShortcutSlotEditorDraft(action: .undo)
    XCTAssertEqual(presetDraft.modifiers, [.command])
    XCTAssertEqual(presetDraft.key, .z)
    XCTAssertEqual(presetDraft.customName, "")
  }

  func testCustomShortcutProtocolDispatchAndSessionEditorInputIsolation() throws {
    let tempDir = try makeTempDir("island-dispatch-isolation")
    defer { try? FileManager.default.removeItem(at: tempDir) }

    // 1. Custom 4-modifier combo & 0-modifier single key dispatch exact protocol InputEvent.key frames.
    let session = try makeTestSession(tempDir: tempDir)
    var sentEvents: [InputEvent] = []
    session.onInputEventSentForTesting = { sentEvents.append($0) }

    let fourModK = CustomMacShortcut(modifiers: [.control, .option, .shift, .command], key: .k)
    var dismissCount = 0
    IslandShortcutDispatcher.perform(
      .custom(fourModK),
      dismissActivePopover: { dismissCount += 1 },
      sendKeyCombo: { mods, sym in session.sendKeyCombo(modifiers: mods, keysym: sym) },
      sendKeyTap: { sym in session.sendKeyTap(keysym: sym) },
      toggleKeyboard: {},
      requestScreenshotShare: {},
      requestDisconnect: {},
      openLibrary: {},
      toggleHostMute: {}
    )
    XCTAssertEqual(dismissCount, 1)
    XCTAssertEqual(
      sentEvents,
      [
        .key(keysym: Keysym.controlLeft, down: true),
        .key(keysym: Keysym.optionLeft, down: true),
        .key(keysym: Keysym.shiftLeft, down: true),
        .key(keysym: Keysym.commandLeft, down: true),
        .key(keysym: UInt32(UnicodeScalar("k").value), down: true),
        .key(keysym: UInt32(UnicodeScalar("k").value), down: false),
        .key(keysym: Keysym.commandLeft, down: false),
        .key(keysym: Keysym.shiftLeft, down: false),
        .key(keysym: Keysym.optionLeft, down: false),
        .key(keysym: Keysym.controlLeft, down: false),
      ]
    )

    sentEvents.removeAll()
    let f11 = CustomMacShortcut(modifiers: [], key: .f11)
    session.sendCustomShortcut(f11)
    XCTAssertEqual(
      sentEvents,
      [
        .key(keysym: Keysym.f11, down: true),
        .key(keysym: Keysym.f11, down: false),
      ]
    )

    // 2. Editor modal hides bottom HUD and fully isolates remote keyboard input.
    XCTAssertFalse(
      SessionBottomBarLayout.isSessionBottomBarVisible(
        isStreaming: true,
        isPresentationSettled: true,
        isScreenLocked: false,
        hasModalSheet: true,
        isLibraryDrawerPresented: false,
        isKeyboardVisible: false,
        isLandscape: true
      )
    )

    let canvas = SessionCanvasViewController()
    canvas.loadViewIfNeeded()
    var textSent: [String] = []
    var combosSent: [([UInt32], UInt32)] = []
    var keysSent: [(UInt32, Bool)] = []
    var systemKeyboardChanges: [Bool] = []
    canvas.onTextInput = { textSent.append($0) }
    canvas.onKeyCombo = { mods, sym in combosSent.append((mods, sym)) }
    canvas.onKeyEvent = { sym, down in keysSent.append((sym, down)) }
    canvas.onSystemKeyboardVisibilityChanged = { systemKeyboardChanges.append($0) }

    // Baseline unblocked
    XCTAssertFalse(canvas.isRemoteKeyboardInputBlocked)
    XCTAssertFalse(canvas.keyCommands?.isEmpty ?? true)

    // Editor sheet open -> isOverlayPresented = true
    canvas.isOverlayPresented = true
    XCTAssertTrue(canvas.isRemoteKeyboardInputBlocked)
    XCTAssertEqual(canvas.keyCommands?.count, 0)

    canvas.insertSoftKeyboardTextForTesting("关闭标签页")
    canvas.handleKeyCommandForTesting(UIKeyCommand(input: "w", modifierFlags: [.command], action: #selector(UIResponder.paste(_:))))
    XCTAssertTrue(textSent.isEmpty)
    XCTAssertTrue(combosSent.isEmpty)
    XCTAssertTrue(keysSent.isEmpty)

    // Local sheet TextField raising system keyboard must NOT leak to canvas avoidance/visibility state.
    NotificationCenter.default.post(
      name: UIResponder.keyboardWillShowNotification,
      object: nil,
      userInfo: [
        UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: CGRect(x: 0, y: 200, width: 874, height: 202)),
        UIResponder.keyboardAnimationDurationUserInfoKey: NSNumber(value: 0.25),
      ]
    )
    XCTAssertTrue(systemKeyboardChanges.isEmpty)

    // Sheet dismissed -> input resumes normally.
    canvas.isOverlayPresented = false
    XCTAssertFalse(canvas.isRemoteKeyboardInputBlocked)
    XCTAssertFalse(canvas.keyCommands?.isEmpty ?? true)
    canvas.insertSoftKeyboardTextForTesting("ok")
    canvas.handleKeyCommandForTesting(UIKeyCommand(input: "w", modifierFlags: [.command], action: #selector(UIResponder.paste(_:))))
    XCTAssertEqual(textSent, ["ok"])
    XCTAssertEqual(combosSent.count, 1)
    XCTAssertEqual(combosSent[0].0, [Keysym.commandLeft])
    XCTAssertEqual(combosSent[0].1, UInt32(UnicodeScalar("w").value))
  }

  // MARK: - 2. HostEditSheetView Opaque Grouped Surface Contrast

  func testEditHostOpaqueGroupedCanvasAndCardContrastAcrossTraits() {
    let traitSets: [(String, UITraitCollection)] = [
      ("Light", UITraitCollection(traitsFrom: [
        UITraitCollection(userInterfaceStyle: .light),
        UITraitCollection(userInterfaceLevel: .base),
      ])),
      ("Dark Base", UITraitCollection(traitsFrom: [
        UITraitCollection(userInterfaceStyle: .dark),
        UITraitCollection(userInterfaceLevel: .base),
      ])),
      ("Dark Elevated", UITraitCollection(traitsFrom: [
        UITraitCollection(userInterfaceStyle: .dark),
        UITraitCollection(userInterfaceLevel: .elevated),
      ])),
    ]

    for (name, traits) in traitSets {
      let bg = rgbComponents(of: VeilSurface.groupedSheetBackground, traits: traits)
      let card = rgbComponents(of: VeilSurface.groupedSheetCardBackground, traits: traits)
      let subcard = rgbComponents(of: VeilSurface.groupedSheetSubcardBackground, traits: traits)

      XCTAssertEqual(bg.a, 1.0, accuracy: 0.001, "\(name) background must be 100% opaque")
      XCTAssertEqual(card.a, 1.0, accuracy: 0.001, "\(name) card must be 100% opaque")
      XCTAssertEqual(subcard.a, 1.0, accuracy: 0.001, "\(name) subcard must be 100% opaque")

      let bgLum = 0.2126 * bg.r + 0.7152 * bg.g + 0.0722 * bg.b
      let cardLum = 0.2126 * card.r + 0.7152 * card.g + 0.0722 * card.b
      XCTAssertGreaterThan(abs(cardLum - bgLum), 0.03, "\(name) card must remain visually distinct from background")
    }
  }

  // MARK: - 3. Per-Device Password Edit & Clear (HostPasswordStore)

  func testPerDevicePasswordSaveModifyClearAndIsolation() async throws {
    let tempDir = try makeTempDir("password")
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let (defaults, suite) = try makeIsolatedDefaults("password")
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = HostPasswordStore(
      service: "com.veil.client.test.pw.\(UUID().uuidString)",
      fallbackFileName: "test-passwords.json",
      fallbackDirectory: tempDir,
      defaults: defaults
    )
    let keyA = "host-pw-a-\(UUID().uuidString)"
    let keyB = "host-pw-b-\(UUID().uuidString)"
    defer {
      store.clearHostData(for: keyA)
      store.clearHostData(for: keyB)
    }

    // Empty validation
    XCTAssertThrowsError(try HostEditPasswordAction.save(password: "", for: keyA, store: store))
    XCTAssertThrowsError(try HostEditPasswordAction.save(password: "secret", for: "", store: store))

    // Initial state
    XCTAssertFalse(store.hasSavedPassword(for: keyA))
    XCTAssertFalse(store.hasSavedPassword(for: keyB))

    let fallbackURL = tempDir.appendingPathComponent("test-passwords.json")
    func persistedFallbackMap() -> [String: String] {
      guard let data = try? Data(contentsOf: fallbackURL) else { return [:] }
      return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    // Save exact password (including intentional leading/trailing spaces)
    let firstBackend = try HostEditPasswordAction.save(password: " first pass ", for: keyA, store: store)
    XCTAssertTrue(store.hasSavedPassword(for: keyA))
    XCTAssertFalse(store.hasSavedPassword(for: keyB))
    if firstBackend == .simulatorFallback {
      // Avoid blocking headless simulator tests on an interactive Face ID modal; inspect exact stored payload directly.
      XCTAssertEqual(persistedFallbackMap()[keyA], " first pass ")
      XCTAssertNil(persistedFallbackMap()[keyB])
    } else {
      let firstRead = await store.loadPassword(for: keyA, reason: "test")
      XCTAssertEqual(firstRead, .unlocked(" first pass "))
    }

    // Modify password for A while saving a distinct password for B
    let updateBackendA = try HostEditPasswordAction.save(password: "Updated#2026!", for: keyA, store: store)
    let saveBackendB = try HostEditPasswordAction.save(password: "HostB-Secret", for: keyB, store: store)
    XCTAssertTrue(store.hasSavedPassword(for: keyA))
    XCTAssertTrue(store.hasSavedPassword(for: keyB))
    if updateBackendA == .simulatorFallback && saveBackendB == .simulatorFallback {
      let map = persistedFallbackMap()
      XCTAssertEqual(map[keyA], "Updated#2026!")
      XCTAssertEqual(map[keyB], "HostB-Secret")
    } else {
      let updatedReadA = await store.loadPassword(for: keyA, reason: "test")
      let readB = await store.loadPassword(for: keyB, reason: "test")
      XCTAssertEqual(updatedReadA, .unlocked("Updated#2026!"))
      XCTAssertEqual(readB, .unlocked("HostB-Secret"))
    }

    // Clear A only — B remains intact
    XCTAssertTrue(HostEditPasswordAction.clear(for: keyA, store: store))
    XCTAssertFalse(store.hasSavedPassword(for: keyA))
    XCTAssertTrue(store.hasSavedPassword(for: keyB))
    let clearedReadA = await store.loadPassword(for: keyA, reason: "test")
    XCTAssertEqual(clearedReadA, .notFound)
    if saveBackendB == .simulatorFallback {
      let map = persistedFallbackMap()
      XCTAssertNil(map[keyA])
      XCTAssertEqual(map[keyB], "HostB-Secret")
    } else {
      let remainingReadB = await store.loadPassword(for: keyB, reason: "test")
      XCTAssertEqual(remainingReadB, .unlocked("HostB-Secret"))
    }
  }

  // MARK: - 4. Per-Device Quality Settings Persistence & Live Pipeline

  func testPerDeviceQualitySettingsDefaultsResolutionPersistenceAndIsolation() throws {
    let tempDir = try makeTempDir("quality")
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let (defaults, suite) = try makeIsolatedDefaults("quality")
    defer { defaults.removePersistentDomain(forName: suite) }

    // Mode resolution matrix
    let autoRes = HostQualitySettings.default.resolved(adaptiveDataSaverEnabled: false)
    XCTAssertEqual(autoRes, ResolvedHostStreamQuality(usesAdaptiveQuality: true, maxBitrateBps: 20_000_000, maxFPS: 60, encodingScale: 1.0))

    let autoSaverRes = HostQualitySettings.default.resolved(adaptiveDataSaverEnabled: true)
    XCTAssertEqual(autoSaverRes, ResolvedHostStreamQuality(usesAdaptiveQuality: true, maxBitrateBps: 8_000_000, maxFPS: 60, encodingScale: 1.0))

    XCTAssertEqual(
      HostQualitySettings(mode: .high).resolved(adaptiveDataSaverEnabled: true),
      ResolvedHostStreamQuality(usesAdaptiveQuality: false, maxBitrateBps: 20_000_000, maxFPS: 60, encodingScale: 1.0)
    )
    XCTAssertEqual(
      HostQualitySettings(mode: .balanced).resolved(adaptiveDataSaverEnabled: false),
      ResolvedHostStreamQuality(usesAdaptiveQuality: false, maxBitrateBps: 10_000_000, maxFPS: 60, encodingScale: 0.85)
    )
    XCTAssertEqual(
      HostQualitySettings(mode: .smooth).resolved(adaptiveDataSaverEnabled: false),
      ResolvedHostStreamQuality(usesAdaptiveQuality: false, maxBitrateBps: 4_000_000, maxFPS: 30, encodingScale: 0.65)
    )
    XCTAssertEqual(
      HostQualitySettings(mode: .custom, customScale: .scale75, customFPS: .fps30, customBitrate: .mbps6)
        .resolved(adaptiveDataSaverEnabled: false),
      ResolvedHostStreamQuality(usesAdaptiveQuality: false, maxBitrateBps: 6_000_000, maxFPS: 30, encodingScale: 0.75)
    )
    XCTAssertEqual(
      HostQualitySettings(mode: .custom, customScale: .auto, customFPS: .auto, customBitrate: .auto)
        .resolved(adaptiveDataSaverEnabled: true),
      ResolvedHostStreamQuality(usesAdaptiveQuality: false, maxBitrateBps: 8_000_000, maxFPS: 60, encodingScale: 1.0)
    )

    // Persistence & isolation across hosts + upsert preservation
    let store = TrustedHostStore(
      service: "com.veil.client.test.quality.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let hostA = TrustedHost(hostKey: "quality-a", name: "Mac A", addresses: [HostEndpoint(host: "10.0.0.1")])
    let hostB = TrustedHost(hostKey: "quality-b", name: "Mac B", addresses: [HostEndpoint(host: "10.0.0.2")])
    try store.upsert(hostA)
    try store.upsert(hostB)

    let settings = AppSettings(defaults: defaults)
    XCTAssertEqual(settings.qualitySettings(for: hostA.hostKey), .default)
    XCTAssertEqual(settings.qualitySettings(for: hostB.hostKey), .default)

    let customA = HostQualitySettings(mode: .custom, customScale: .scale50, customFPS: .fps30, customBitrate: .mbps3)
    settings.setQualitySettings(customA, for: hostA.hostKey)
    try store.updateQualitySettings(hostKey: hostA.hostKey, quality: customA)

    try store.upsert(TrustedHost(hostKey: hostA.hostKey, name: "Mac A", addresses: [HostEndpoint(host: "10.0.0.3")]))
    XCTAssertEqual(store.host(forKey: hostA.hostKey)?.resolvedQualitySettings, customA)
    XCTAssertEqual(store.host(forKey: hostB.hostKey)?.resolvedQualitySettings, .default)

    let reloaded = AppSettings(defaults: defaults)
    XCTAssertEqual(reloaded.qualitySettings(for: hostA.hostKey), customA)
    XCTAssertEqual(reloaded.qualitySettings(for: hostB.hostKey), .default)
  }

  func testSessionQualityPipelineBatchAHostFeaturesAsyncLegacyFallbackAndHostIsolation() throws {
    let tempDir = try makeTempDir("pipeline")
    defer { try? FileManager.default.removeItem(at: tempDir) }

    // 1. Batch A host with .dynamicStreamControl arriving BEFORE .sessionReady + fixed .smooth preset
    let session = try makeTestSession(tempDir: tempDir)
    var sentRequests: [ControlRequest] = []
    session.onControlRequestSentForTesting = { sentRequests.append($0) }

    let smooth = HostQualitySettings(mode: .smooth)
    session.connect(
      to: [HostEndpoint(host: "127.0.0.1", port: 5988)],
      expectedHostKey: "host-smooth",
      viewportSize: DisplaySize(width: 1280, height: 800),
      adaptiveDataSaver: false,
      qualitySettings: smooth
    )
    XCTAssertFalse(session.adaptiveQualityController.isEnabled)
    session.handleControlResponseForTesting(
      .hello(host: HostInfo(computerName: "BatchA", platform: .macos, features: HostFeature.baselineV1, controller: nil, locked: nil))
    )
    session.handleBottleMessageForTesting(HostFeature.encodeExtensionBottle([.dynamicStreamControl]))
    sentRequests.removeAll()
    session.handleControlResponseForTesting(
      .sessionReady(display: DisplaySize(width: 1280, height: 800), videoCodec: .hevc, audioCodec: .aacELD)
    )
    XCTAssertTrue(sentRequests.contains(.setMaxBitrate(bitrate: 4_000_000)))
    XCTAssertTrue(sentRequests.contains(.setMaxFPS(fps: 30)))
    XCTAssertTrue(sentRequests.contains(.setScale(scale: 0.65)))
    XCTAssertEqual(session.appliedEncodingScale, 0.65, accuracy: 0.001)

    // Severe congestion must NOT trigger adaptive downgrade while manual mode is active.
    let severe = makeSevereCongestionSnapshot()
    let t0 = ContinuousClock.now
    XCTAssertFalse(session.adaptiveQualityController.evaluate(snapshot: severe, dataSaverEnabled: false, now: t0))
    XCTAssertFalse(session.adaptiveQualityController.evaluate(snapshot: severe, dataSaverEnabled: false, now: t0 + .seconds(3)))

    // Mid-session live change to .custom (75% / 60fps / 6 Mbps) immediately dispatches all three controls.
    sentRequests.removeAll()
    let custom = HostQualitySettings(mode: .custom, customScale: .scale75, customFPS: .fps60, customBitrate: .mbps6)
    session.applyHostQualitySettings(custom)
    XCTAssertTrue(sentRequests.contains(.setMaxBitrate(bitrate: 6_000_000)))
    XCTAssertTrue(sentRequests.contains(.setMaxFPS(fps: 60)))
    XCTAssertTrue(sentRequests.contains(.setScale(scale: 0.75)))

    // PiP enter/exit preserves user's custom manual quality rather than resetting to auto 20M/1.0.
    sentRequests.removeAll()
    session.setPictureInPicturePowerSave(true)
    XCTAssertTrue(sentRequests.contains(.setMaxBitrate(bitrate: AdaptiveQualityTier.pipPowerSaveBitrateBps)))
    XCTAssertTrue(sentRequests.contains(.setMaxFPS(fps: 1)))
    sentRequests.removeAll()
    session.setPictureInPicturePowerSave(false)
    XCTAssertTrue(sentRequests.contains(.setMaxBitrate(bitrate: 6_000_000)))
    XCTAssertTrue(sentRequests.contains(.setMaxFPS(fps: 60)))

    // Disconnect clears per-host quality state so next .auto host starts cleanly with adaptive enabled.
    session.disconnect()
    XCTAssertEqual(session.hostQualitySettings, .default)
    XCTAssertTrue(session.adaptiveQualityController.isEnabled)

    // 2. Async .hostFeatures arriving AFTER .sessionReady on Batch A host
    let asyncSession = try makeTestSession(tempDir: tempDir)
    var asyncRequests: [ControlRequest] = []
    asyncSession.onControlRequestSentForTesting = { asyncRequests.append($0) }
    asyncSession.connect(
      to: [HostEndpoint(host: "127.0.0.1", port: 5988)],
      expectedHostKey: "host-balanced",
      viewportSize: DisplaySize(width: 1280, height: 800),
      qualitySettings: HostQualitySettings(mode: .balanced)
    )
    asyncSession.handleControlResponseForTesting(
      .hello(host: HostInfo(computerName: "AsyncBatchA", platform: .macos, features: HostFeature.baselineV1, controller: nil, locked: nil))
    )
    asyncRequests.removeAll()
    asyncSession.handleControlResponseForTesting(
      .sessionReady(display: DisplaySize(width: 1280, height: 800), videoCodec: .hevc, audioCodec: .aacELD)
    )
    // Before .hostFeatures arrives, only bitrate is sent (safe v0.1.4 degradation).
    XCTAssertTrue(asyncRequests.contains(.setMaxBitrate(bitrate: 10_000_000)))
    XCTAssertFalse(asyncRequests.contains(where: { if case .setMaxFPS = $0 { true } else { false } }))
    XCTAssertFalse(asyncRequests.contains(where: { if case .setScale = $0 { true } else { false } }))

    asyncRequests.removeAll()
    asyncSession.handleControlResponseForTesting(
      .hostFeatures(features: HostFeature.baselineV1 + [.dynamicStreamControl])
    )
    XCTAssertTrue(asyncRequests.contains(.setMaxFPS(fps: 60)))
    XCTAssertTrue(asyncRequests.contains(.setScale(scale: 0.85)))
    asyncSession.disconnect()

    // 3. Legacy v0.1.4 host: never sends setMaxFPS or setScale even for manual .custom preset
    let legacySession = try makeTestSession(tempDir: tempDir)
    var legacyRequests: [ControlRequest] = []
    legacySession.onControlRequestSentForTesting = { legacyRequests.append($0) }
    legacySession.connect(
      to: [HostEndpoint(host: "127.0.0.1", port: 5988)],
      expectedHostKey: "host-legacy",
      viewportSize: DisplaySize(width: 1280, height: 800),
      qualitySettings: HostQualitySettings(mode: .custom, customScale: .scale50, customFPS: .fps30, customBitrate: .mbps3)
    )
    legacySession.handleControlResponseForTesting(
      .hello(host: HostInfo(computerName: "Legacy014", platform: .macos, features: HostFeature.baselineV1, controller: nil, locked: nil))
    )
    legacyRequests.removeAll()
    legacySession.handleControlResponseForTesting(
      .sessionReady(display: DisplaySize(width: 1280, height: 800), videoCodec: .hevc, audioCodec: .aacELD)
    )
    XCTAssertTrue(legacyRequests.contains(.setMaxBitrate(bitrate: 3_000_000)))
    XCTAssertFalse(legacyRequests.contains(where: { if case .setMaxFPS = $0 { true } else { false } }))
    XCTAssertFalse(legacyRequests.contains(where: { if case .setScale = $0 { true } else { false } }))
    XCTAssertEqual(legacySession.appliedEncodingScale, 1.0, accuracy: 0.001)
    legacySession.disconnect()

    // 4. .auto host keeps adaptive quality enabled
    let autoSession = try makeTestSession(tempDir: tempDir)
    autoSession.connect(
      to: [HostEndpoint(host: "127.0.0.1", port: 5988)],
      expectedHostKey: "host-auto",
      viewportSize: DisplaySize(width: 1280, height: 800),
      qualitySettings: .default
    )
    autoSession.handleControlResponseForTesting(
      .hello(host: HostInfo(computerName: "AutoHost", platform: .macos, features: HostFeature.baselineV1, controller: nil, locked: nil))
    )
    autoSession.handleControlResponseForTesting(
      .sessionReady(display: DisplaySize(width: 1280, height: 800), videoCodec: .hevc, audioCodec: .aacELD)
    )
    XCTAssertTrue(autoSession.adaptiveQualityController.isEnabled)
    autoSession.disconnect()
  }

  // MARK: - 5. Landscape-Only Status Bar & Home Indicator Hiding

  func testLandscapeOnlySystemChromeHidingPolicyAndUIKitControllers() throws {
    // 1. Policy matrix: ONLY active non-pairing landscape sessions hide status bar & auto-hide Home indicator.
    XCTAssertEqual(
      SessionSystemChromePolicy.resolve(isSessionPresented: false, isInteractivePairing: false, screenSize: CGSize(width: 402, height: 874)),
      .systemDefault
    )
    XCTAssertEqual(
      SessionSystemChromePolicy.resolve(isSessionPresented: false, isInteractivePairing: false, screenSize: CGSize(width: 874, height: 402)),
      .systemDefault
    )
    XCTAssertEqual(
      SessionSystemChromePolicy.resolve(isSessionPresented: true, isInteractivePairing: false, screenSize: CGSize(width: 402, height: 874)),
      .systemDefault
    )
    XCTAssertEqual(
      SessionSystemChromePolicy.resolve(isSessionPresented: true, isInteractivePairing: true, screenSize: CGSize(width: 874, height: 402)),
      .systemDefault
    )

    for size in [
      CGSize(width: 812, height: 375),
      CGSize(width: 852, height: 393),
      CGSize(width: 874, height: 402),
      CGSize(width: 956, height: 440),
      CGSize(width: 1210, height: 834),
    ] {
      let policy = SessionSystemChromePolicy.resolve(
        isSessionPresented: true,
        isInteractivePairing: false,
        screenSize: size
      )
      XCTAssertTrue(policy.hidesStatusBar, "Landscape session \(size) must hide status bar")
      XCTAssertTrue(policy.autoHidesHomeIndicator, "Landscape session \(size) must auto-hide Home indicator")
    }

    // 2. SessionCanvasViewController UIKit appearance overrides sync accurately.
    let canvas = SessionCanvasViewController()
    XCTAssertFalse(canvas.prefersStatusBarHidden)
    XCTAssertFalse(canvas.prefersHomeIndicatorAutoHidden)
    XCTAssertEqual(canvas.preferredScreenEdgesDeferringSystemGestures, .all)

    canvas.hidesLandscapeSystemChrome = true
    XCTAssertTrue(canvas.prefersStatusBarHidden)
    XCTAssertTrue(canvas.prefersHomeIndicatorAutoHidden)
    XCTAssertEqual(canvas.preferredStatusBarUpdateAnimation, .fade)
    XCTAssertEqual(canvas.preferredScreenEdgesDeferringSystemGestures, .all)

    canvas.hidesLandscapeSystemChrome = false
    XCTAssertFalse(canvas.prefersStatusBarHidden)
    XCTAssertFalse(canvas.prefersHomeIndicatorAutoHidden)

    // 3. Top-most SessionHUDOverlayWindowController / PassthroughHUDHostingController toggles cleanly.
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let hudController = SessionHUDOverlayWindowController()
    defer { hudController.teardown() }

    hudController.update(
      in: scene,
      isVisible: true,
      hasActivePopover: false,
      interactiveRects: [],
      hidesLandscapeSystemChrome: false
    ) { Color.clear }
    XCTAssertFalse(hudController.debugPrefersStatusBarHidden)
    XCTAssertFalse(hudController.debugPrefersHomeIndicatorAutoHidden)

    hudController.update(
      in: scene,
      isVisible: true,
      hasActivePopover: false,
      interactiveRects: [],
      hidesLandscapeSystemChrome: true
    ) { Color.clear }
    XCTAssertTrue(hudController.debugPrefersStatusBarHidden)
    XCTAssertTrue(hudController.debugPrefersHomeIndicatorAutoHidden)

    hudController.update(
      in: scene,
      isVisible: true,
      hasActivePopover: false,
      interactiveRects: [],
      hidesLandscapeSystemChrome: false
    ) { Color.clear }
    XCTAssertFalse(hudController.debugPrefersStatusBarHidden)
    XCTAssertFalse(hudController.debugPrefersHomeIndicatorAutoHidden)
  }

  func testDynamicIslandCornerSlotsUnaffectedWhenLandscapeSystemChromeHidden() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let specs: [(name: String, size: CGSize, cutout: CGFloat, safeBottom: CGFloat)] = [
      ("375pt mini/X", CGSize(width: 812, height: 375), 44, 21),
      ("393pt 15/16 Pro", CGSize(width: 852, height: 393), 59, 21),
      ("402pt 17/17 Pro", CGSize(width: 874, height: 402), 62, 20),
      ("440pt Pro Max", CGSize(width: 956, height: 440), 62, 20),
    ]

    for spec in specs {
      let policy = SessionSystemChromePolicy.resolve(
        isSessionPresented: true,
        isInteractivePairing: false,
        screenSize: spec.size
      )
      XCTAssertTrue(policy.hidesStatusBar)
      XCTAssertTrue(policy.autoHidesHomeIndicator)

      for isIslandOnRight in [false, true] {
        let leadingCutout = isIslandOnRight ? 0 : spec.cutout
        let trailingCutout = isIslandOnRight ? spec.cutout : 0
        let islandGeo = try XCTUnwrap(
          LandscapeIslandShortcutGeometry.resolve(
            screenSize: spec.size,
            leadingCutoutInset: leadingCutout,
            trailingCutoutInset: trailingCutout
          )
        )
        XCTAssertEqual(
          islandGeo.centerReservedGap,
          LandscapeIslandShortcutGeometry.islandChannelClearance,
          accuracy: 0.001,
          spec.name
        )
        XCTAssertEqual(
          islandGeo.islandEdgeGap,
          LandscapeIslandShortcutGeometry.islandEdgeGap,
          accuracy: 0.001,
          spec.name
        )

        // Compare rects with nominal safeBottom vs collapsed safeBottom == 0 (auto-hidden Home indicator).
        let rectsNominal = SessionBottomBarLayout.fallbackInteractiveRects(
          screenSize: spec.size,
          safeAreaBottom: spec.safeBottom,
          showsTouchBar: true,
          leadingCutoutInset: leadingCutout,
          trailingCutoutInset: trailingCutout,
          isDrawerPresented: false,
          islandShortcuts: .default
        )
        let rectsHiddenHomeBar = SessionBottomBarLayout.fallbackInteractiveRects(
          screenSize: spec.size,
          safeAreaBottom: 0,
          showsTouchBar: true,
          leadingCutoutInset: leadingCutout,
          trailingCutoutInset: trailingCutout,
          isDrawerPresented: false,
          islandShortcuts: .default
        )
        XCTAssertEqual(rectsNominal, rectsHiddenHomeBar, "\(spec.name) slot rects must be invariant when Home bar hides")

        let hudController = SessionHUDOverlayWindowController()
        defer { hudController.teardown() }
        hudController.update(
          in: scene,
          isVisible: true,
          hasActivePopover: false,
          interactiveRects: rectsHiddenHomeBar,
          hidesLandscapeSystemChrome: true
        ) { Color.clear }
        let hudWindow = try XCTUnwrap(hudController.window)
        hudWindow.bounds = CGRect(origin: .zero, size: spec.size)
        hudWindow.layoutIfNeeded()
        XCTAssertTrue(hudController.debugPrefersStatusBarHidden)
        XCTAssertTrue(hudController.debugPrefersHomeIndicatorAutoHidden)

        // Verify top/bottom island slots remain hit-testable while the Dynamic Island center passes through.
        XCTAssertNotNil(hudWindow.hitTest(CGPoint(x: islandGeo.topSlotFrame.midX, y: islandGeo.topSlotFrame.midY), with: nil))
        XCTAssertNotNil(hudWindow.hitTest(CGPoint(x: islandGeo.bottomSlotFrame.midX, y: islandGeo.bottomSlotFrame.midY), with: nil))
        XCTAssertNil(hudWindow.hitTest(CGPoint(x: islandGeo.topSlotFrame.midX, y: spec.size.height * 0.5), with: nil))
      }
    }
  }

  // MARK: - Both-Sides Landscape HUD Disappearance & Self-Healing Regressions

  @MainActor
  func testStrayKeyboardWillShowDoesNotHideBothSidesLandscapeHUD() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    let vc = SessionCanvasViewController()
    window.rootViewController = vc
    window.bounds = CGRect(x: 0, y: 0, width: 874, height: 402)
    window.isHidden = false
    defer { window.isHidden = true }
    vc.view.frame = window.bounds
    vc.view.layoutIfNeeded()

    var systemStates: [Bool] = []
    vc.onSystemKeyboardVisibilityChanged = { systemStates.append($0) }

    // Stray OS keyboardWillShow / keyboardDidShow while Veil's inputViewProxy is NOT first responder
    // (e.g. Passkey Touch ID modal, AutoFill bar, or transition chrome) must never flip system keyboard visible.
    let strayFrame = CGRect(x: 0, y: 210, width: 874, height: 192)
    NotificationCenter.default.post(
      name: UIResponder.keyboardWillShowNotification,
      object: nil,
      userInfo: [
        UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: strayFrame),
        UIResponder.keyboardAnimationDurationUserInfoKey: NSNumber(value: 0.25),
      ]
    )
    NotificationCenter.default.post(
      name: UIResponder.keyboardDidShowNotification,
      object: nil,
      userInfo: [
        UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: strayFrame),
        UIResponder.keyboardAnimationDurationUserInfoKey: NSNumber(value: 0.25),
      ]
    )

    XCTAssertFalse(vc.isSystemKeyboardVisible)
    XCTAssertFalse(vc.isAwaitingSoftKeyboard)
    XCTAssertEqual(vc.keyboardAvoidanceOffsetY, 0, accuracy: 0.01)
    XCTAssertTrue(systemStates.isEmpty)
    XCTAssertTrue(
      SessionBottomBarLayout.isSessionBottomBarVisible(
        isStreaming: true,
        isPresentationSettled: true,
        isScreenLocked: false,
        hasModalSheet: false,
        isLibraryDrawerPresented: false,
        isKeyboardVisible: vc.isSystemKeyboardVisible || vc.isInputFirstResponder || vc.isAwaitingSoftKeyboard,
        isLandscape: true
      )
    )
  }

  @MainActor
  func testReconcileKeyboardStateSelfHealsStuckSystemAndPendingKeyboardForLandscapeHUD() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    let vc = SessionCanvasViewController()
    window.rootViewController = vc
    window.bounds = CGRect(x: 0, y: 0, width: 874, height: 402)
    window.isHidden = false
    defer { window.isHidden = true }
    vc.view.frame = window.bounds
    vc.view.layoutIfNeeded()

    var systemStates: [Bool] = []
    var keyboardStates: [Bool] = []
    vc.onSystemKeyboardVisibilityChanged = { systemStates.append($0) }
    vc.onKeyboardStateChanged = { keyboardStates.append($0) }

    // 1. Stuck system keyboard state when UIKit drops hide notification without Veil holding first responder.
    vc.handleKeyboardFrameChangeForTesting(
      endFrameInView: CGRect(x: 0, y: 202, width: 874, height: 200),
      isHiding: false,
      duration: 0,
      now: 1.0
    )
    XCTAssertTrue(vc.isSystemKeyboardVisible)
    XCTAssertFalse(
      SessionBottomBarLayout.isSessionBottomBarVisible(
        isStreaming: true,
        isPresentationSettled: true,
        isScreenLocked: false,
        hasModalSheet: false,
        isLibraryDrawerPresented: false,
        isKeyboardVisible: vc.isSystemKeyboardVisible,
        isLandscape: true
      )
    )

    systemStates.removeAll()
    keyboardStates.removeAll()
    XCTAssertTrue(vc.reconcileKeyboardStateIfNeeded(force: true))
    XCTAssertFalse(vc.isSystemKeyboardVisible)
    XCTAssertFalse(vc.isAwaitingSoftKeyboard)
    XCTAssertEqual(systemStates, [false])
    XCTAssertTrue(
      SessionBottomBarLayout.isSessionBottomBarVisible(
        isStreaming: true,
        isPresentationSettled: true,
        isScreenLocked: false,
        hasModalSheet: false,
        isLibraryDrawerPresented: false,
        isKeyboardVisible: vc.isSystemKeyboardVisible || vc.isInputFirstResponder || vc.isAwaitingSoftKeyboard,
        isLandscape: true
      )
    )

    // 2. Stuck soft-keyboard intent when view did not hold first responder clears cleanly on forced reconcile.
    // Note: without makeKeyAndVisible in unit test host, window is still attached so forced reconcile clears pending state.
    vc.setSoftKeyboardVisible(true)
    keyboardStates.removeAll()
    if !vc.isInputFirstResponder {
      XCTAssertTrue(vc.reconcileKeyboardStateIfNeeded(force: true))
      XCTAssertFalse(vc.isAwaitingSoftKeyboard)
      XCTAssertEqual(keyboardStates, [false])
    }
  }

  @MainActor
  func testDrawerExternalDragAxisFlipRestoresHUDOverlayAlphaAndSettleState() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    let container = UIView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
    let hostVC = UIViewController()
    hostVC.view.addSubview(container)
    window.rootViewController = hostVC
    window.bounds = CGRect(x: 0, y: 0, width: 1000, height: 1000)
    window.isHidden = false
    defer { window.isHidden = true }

    let drawer = DrawerPresentationController()
    hostVC.addChild(drawer)
    drawer.view.frame = container.bounds
    container.addSubview(drawer.view)
    drawer.didMove(toParent: hostVC)
    drawer.traitOverrides.horizontalSizeClass = .compact
    drawer.traitOverrides.verticalSizeClass = .regular
    drawer.view.layoutIfNeeded()

    var alphaUpdates: [CGFloat] = []
    var dockSettles: [DockSheetDetentStage] = []
    var trailingSettles: [Bool] = []
    drawer.onTrailingInteractiveHUDAlphaChanged = { alpha, _ in
      alphaUpdates.append(alpha)
    }
    drawer.onExternalDockDragSettled = { stage in
      dockSettles.append(stage)
    }
    drawer.onExternalTrailingDragSettled = { isOpen in
      trailingSettles.append(isOpen)
    }

    // 1. Portrait bottom dock drag interrupted by rotation into landscape.
    drawer.beginExternalBottomDockDrag()
    _ = drawer.updateExternalBottomDockDrag(translationY: -96)
    XCTAssertTrue(drawer.isAnyInteractiveDragActiveForHUD)

    alphaUpdates.removeAll()
    dockSettles.removeAll()
    drawer.traitOverrides.verticalSizeClass = .compact
    container.frame = CGRect(x: 0, y: 0, width: 874, height: 402)
    drawer.view.frame = container.bounds
    drawer.view.setNeedsLayout()
    drawer.view.layoutIfNeeded()
    drawer.endExternalBottomDockDrag(translationY: -96, velocityY: 0)

    XCTAssertFalse(drawer.isAnyInteractiveDragActiveForHUD)
    XCTAssertEqual(alphaUpdates.last ?? -1, 1.0, accuracy: 0.001)
    XCTAssertEqual(dockSettles, [.collapsed])

    // 2. Landscape trailing drag interrupted by rotation into portrait.
    drawer.beginExternalTrailingEdgeDrag()
    _ = drawer.updateExternalTrailingEdgeDrag(translationX: -120)
    XCTAssertTrue(drawer.isAnyInteractiveDragActiveForHUD)

    alphaUpdates.removeAll()
    trailingSettles.removeAll()
    drawer.traitOverrides.verticalSizeClass = .regular
    container.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    drawer.view.frame = container.bounds
    drawer.view.setNeedsLayout()
    drawer.view.layoutIfNeeded()
    drawer.endExternalTrailingEdgeDrag(translationX: -120, velocityX: 0)

    XCTAssertFalse(drawer.isAnyInteractiveDragActiveForHUD)
    XCTAssertEqual(alphaUpdates.last ?? -1, 1.0, accuracy: 0.001)
    XCTAssertEqual(trailingSettles, [false])
  }

  @MainActor
  func testHUDOverlayControllerIdleUpdateHealsZeroAlphaHiddenAndWindowLevelOnBothSides() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let hudController = SessionHUDOverlayWindowController()
    defer { hudController.teardown() }

    let landscapeSize = CGSize(width: 874, height: 402)
    let interactiveRects = SessionBottomBarLayout.fallbackInteractiveRects(
      screenSize: landscapeSize,
      safeAreaBottom: 20,
      showsTouchBar: true,
      leadingCutoutInset: 62,
      trailingCutoutInset: 0,
      isDrawerPresented: false,
      islandShortcuts: .default
    )
    let islandGeo = try XCTUnwrap(
      LandscapeIslandShortcutGeometry.resolve(
        screenSize: landscapeSize,
        leadingCutoutInset: 62,
        trailingCutoutInset: 0
      )
    )
    let rightRailGeo = SessionBottomBarLayout.rightRailGeometry(
      screenHeight: landscapeSize.height,
      showsTouchBar: true,
      trailingCutoutInset: 0,
      isDrawerPresented: false
    )

    hudController.update(
      in: scene,
      isVisible: true,
      hasActivePopover: false,
      interactiveRects: interactiveRects,
      hidesLandscapeSystemChrome: true,
      isDrawerDragging: false
    ) { Color.clear }

    let hudWindow = try XCTUnwrap(hudController.window)
    hudWindow.bounds = CGRect(origin: .zero, size: landscapeSize)
    hudWindow.layoutIfNeeded()

    // While actively dragging drawer, dockFadeAlpha = 0 must be preserved cleanly.
    hudController.setDockFadeAlpha(0.0, animated: false)
    hudController.update(
      in: scene,
      isVisible: true,
      hasActivePopover: false,
      interactiveRects: interactiveRects,
      hidesLandscapeSystemChrome: true,
      isDrawerDragging: true
    ) { Color.clear }
    XCTAssertEqual(hudController.debugDockFadeAlpha, 0.0, accuracy: 0.001)

    // Corrupt window/level/hidden state alongside alpha = 0 while idle -> single idle update heals BOTH sides.
    hudWindow.alpha = 0.0
    hudWindow.isHidden = true
    hudWindow.windowLevel = .normal
    hudWindow.rootViewController?.view.isHidden = true

    hudController.update(
      in: scene,
      isVisible: true,
      hasActivePopover: false,
      interactiveRects: interactiveRects,
      hidesLandscapeSystemChrome: true,
      isDrawerDragging: false
    ) { Color.clear }

    XCTAssertEqual(hudController.debugDockFadeAlpha, 1.0, accuracy: 0.001)
    XCTAssertEqual(hudWindow.alpha, 1.0, accuracy: 0.001)
    XCTAssertFalse(hudWindow.isHidden)
    XCTAssertFalse(hudWindow.rootViewController?.view.isHidden ?? true)
    XCTAssertEqual(hudWindow.rootViewController?.view.alpha ?? -1, 1.0, accuracy: 0.001)
    XCTAssertEqual(hudWindow.windowLevel.rawValue, UIWindow.Level.normal.rawValue + 1, accuracy: 0.001)

    // Both left Dynamic Island shortcut slots and right 4-button rail must hit-test cleanly.
    XCTAssertNotNil(hudWindow.hitTest(CGPoint(x: islandGeo.topSlotFrame.midX, y: islandGeo.topSlotFrame.midY), with: nil))
    XCTAssertNotNil(hudWindow.hitTest(CGPoint(x: islandGeo.bottomSlotFrame.midX, y: islandGeo.bottomSlotFrame.midY), with: nil))
    let moreFrame = rightRailGeo.buttonFrame(at: rightRailGeo.buttonCount - 1, inScreenWidth: landscapeSize.width, isLeading: false)
    XCTAssertNotNil(hudWindow.hitTest(CGPoint(x: moreFrame.midX, y: moreFrame.midY), with: nil))
  }
}
