import PinnaceProtocol
import SwiftUI
import XCTest
@testable import PinnaceClient

final class M5DrawerDetentsTests: XCTestCase {
  func testTwoStageDetentMappingAndDirectPeekToLargeProgression() {
    XCTAssertEqual(DockSheetDetentStage.peekFraction, 0.45, accuracy: 0.0001)

    XCTAssertEqual(DockSheetDetentStage.from(detent: DockSheetDetentStage.peekDetent, isPresented: false), .collapsed)
    XCTAssertEqual(DockSheetDetentStage.from(detent: DockSheetDetentStage.peekDetent, isPresented: true), .peek)
    XCTAssertEqual(DockSheetDetentStage.from(detent: .large, isPresented: true), .large)

    XCTAssertEqual(DockSheetDetentStage.collapsed.nominalSheetFraction, 0.0, accuracy: 0.0001)
    XCTAssertEqual(DockSheetDetentStage.peek.nominalSheetFraction, 0.45, accuracy: 0.0001)
    XCTAssertEqual(DockSheetDetentStage.large.nominalSheetFraction, 1.0, accuracy: 0.0001)

    // Two-detent progression upward: collapsed -> peek (0.45) -> large
    var stage: DockSheetDetentStage = .collapsed
    stage = DockSheetDetentController.stageOnDragEnd(initialStage: stage, translationY: -90, predictedEndTranslationY: -320)
    XCTAssertEqual(stage, .peek)

    stage = DockSheetDetentController.stageOnDragEnd(initialStage: stage, translationY: -90, predictedEndTranslationY: -320)
    XCTAssertEqual(stage, .large)

    // Two-detent progression downward: large -> peek (0.45) -> collapsed
    stage = DockSheetDetentController.stageOnDragEnd(initialStage: stage, translationY: 85, predictedEndTranslationY: 280)
    XCTAssertEqual(stage, .peek)

    stage = DockSheetDetentController.stageOnDragEnd(initialStage: stage, translationY: 85, predictedEndTranslationY: 220)
    XCTAssertEqual(stage, .collapsed)
  }

  func testContinuousBackgroundSessionScaleInterpolationZeroNinetyFourToZeroEightyEight() {
    let closed = DockSheetDetentController.interpolatedBackdropMetrics(sheetFraction: 0.0)
    XCTAssertEqual(closed.scale, 1.00, accuracy: 0.0001)
    XCTAssertEqual(closed.dimOpacity, 0.00, accuracy: 0.0001)

    let midToPeek = DockSheetDetentController.interpolatedBackdropMetrics(sheetFraction: 0.225)
    XCTAssertEqual(midToPeek.scale, 0.97, accuracy: 0.001)

    let peek = DockSheetDetentController.interpolatedBackdropMetrics(sheetFraction: 0.45)
    XCTAssertEqual(peek.scale, 0.94, accuracy: 0.0001)

    let midPeekToLarge = DockSheetDetentController.interpolatedBackdropMetrics(sheetFraction: 0.69)
    XCTAssertEqual(midPeekToLarge.scale, 0.91, accuracy: 0.001)

    let large = DockSheetDetentController.interpolatedBackdropMetrics(sheetFraction: 0.93)
    XCTAssertEqual(large.scale, 0.88, accuracy: 0.0001)

    let full = DockSheetDetentController.interpolatedBackdropMetrics(sheetFraction: 1.0)
    XCTAssertEqual(full.scale, 0.88, accuracy: 0.0001)

    var previousScale: CGFloat = 1.01
    for step in 0...50 {
      let f = CGFloat(step) / 50.0
      let s = DockSheetDetentController.interpolatedBackdropMetrics(sheetFraction: f).scale
      XCTAssertLessThanOrEqual(s, previousScale + 0.00001)
      previousScale = s
    }
  }

  func testDynamicDrawerRowsForHeightBoundariesStageFloorAndEightPointHysteresis() {
    // Reference iPhone 17 / 17 Pro (874pt screen): header=490, cell=116, spacing=10 (stride=126)
    // T(2) = 490 + 2*126 = 742pt; T(3) = 490 + 3*126 = 868pt; T(4) = 490 + 4*126 = 994pt
    XCTAssertEqual(DrawerWindowRowCalculator.thresholdHeight(forRows: 2), 742, accuracy: 0.001)
    XCTAssertEqual(DrawerWindowRowCalculator.thresholdHeight(forRows: 3), 868, accuracy: 0.001)
    XCTAssertEqual(DrawerWindowRowCalculator.thresholdHeight(forRows: 4), 994, accuracy: 0.001)

    // Detent resting heights without hysteresis history:
    // 0.45 peek (~393pt) -> 1 row; .large (~820pt) -> 2 rows; pulled higher -> 3+ rows
    XCTAssertEqual(DrawerWindowRowCalculator.rows(forHeight: 393, stage: .peek), 1)
    XCTAssertEqual(DrawerWindowRowCalculator.rows(forHeight: 741.9, stage: .peek), 1)
    XCTAssertEqual(DrawerWindowRowCalculator.rows(forHeight: 742.0, stage: .peek), 2)
    XCTAssertEqual(DrawerWindowRowCalculator.rows(forHeight: 820, stage: .large), 2)
    XCTAssertEqual(DrawerWindowRowCalculator.rows(forHeight: 868, stage: .large), 3)
    XCTAssertEqual(DrawerWindowRowCalculator.rows(forHeight: 1000, stage: .large), 4)

    // Stage floor guarantees .large always shows at least 2 rows even on compact viewports
    XCTAssertEqual(DrawerWindowRowCalculator.rows(forHeight: 480, stage: .large), 2)

    // 8pt hysteresis deadband around T(2) = 742pt -> deadband [738, 746):
    // Rising from 1 row requires >= 746pt (+4pt above 742)
    var currentRows = 1
    currentRows = DrawerWindowRowCalculator.rows(forHeight: 742.0, stage: .peek, previousRows: currentRows)
    XCTAssertEqual(currentRows, 1)
    currentRows = DrawerWindowRowCalculator.rows(forHeight: 745.9, stage: .peek, previousRows: currentRows)
    XCTAssertEqual(currentRows, 1)
    currentRows = DrawerWindowRowCalculator.rows(forHeight: 746.0, stage: .peek, previousRows: currentRows)
    XCTAssertEqual(currentRows, 2)

    // Falling from 2 rows holds 2 throughout [738, 746) and only drops to 1 below 738pt (-4pt below 742)
    currentRows = DrawerWindowRowCalculator.rows(forHeight: 741.0, stage: .peek, previousRows: currentRows)
    XCTAssertEqual(currentRows, 2)
    currentRows = DrawerWindowRowCalculator.rows(forHeight: 738.0, stage: .peek, previousRows: currentRows)
    XCTAssertEqual(currentRows, 2)
    currentRows = DrawerWindowRowCalculator.rows(forHeight: 737.9, stage: .peek, previousRows: currentRows)
    XCTAssertEqual(currentRows, 1)

    // 8pt hysteresis deadband around T(3) = 868pt -> deadband [864, 872):
    currentRows = 2
    currentRows = DrawerWindowRowCalculator.rows(forHeight: 871.5, stage: .large, previousRows: currentRows)
    XCTAssertEqual(currentRows, 2)
    currentRows = DrawerWindowRowCalculator.rows(forHeight: 872.0, stage: .large, previousRows: currentRows)
    XCTAssertEqual(currentRows, 3)
    currentRows = DrawerWindowRowCalculator.rows(forHeight: 864.0, stage: .large, previousRows: currentRows)
    XCTAssertEqual(currentRows, 3)
    currentRows = DrawerWindowRowCalculator.rows(forHeight: 863.9, stage: .large, previousRows: currentRows)
    XCTAssertEqual(currentRows, 2)
  }

  func testReflowPlannerPreservesUniqueMatchedGeometryIDsAcrossAllRowTransitions() {
    func makeWin(_ id: UInt32, _ pid: Int32, _ title: String, _ app: String, _ path: String) -> RunningWindowItem {
      RunningWindowItem(
        window: LauncherWindow(
          id: id,
          pid: pid,
          title: title,
          appName: app,
          appPath: path,
          width: 1440,
          height: 900
        ),
        isActiveOnSession: id == 101
      )
    }

    let multiGroups: [AppWindowGroup] = [
      AppWindowGroup(
        id: "/Applications/WeChat.app",
        appName: "微信",
        appPath: "/Applications/WeChat.app",
        windows: [makeWin(101, 10, "聊天", "微信", "/Applications/WeChat.app")]
      ),
      AppWindowGroup(
        id: "/Applications/Safari.app",
        appName: "Safari",
        appPath: "/Applications/Safari.app",
        windows: [
          makeWin(201, 20, "Docs", "Safari", "/Applications/Safari.app"),
          makeWin(202, 20, "PR #42", "Safari", "/Applications/Safari.app"),
        ]
      ),
      AppWindowGroup(
        id: "/System/Applications/Mail.app",
        appName: "邮件",
        appPath: "/System/Applications/Mail.app",
        windows: [
          makeWin(301, 30, "收件箱", "邮件", "/System/Applications/Mail.app"),
          makeWin(202, 30, "Duplicate Defensive", "邮件", "/System/Applications/Mail.app"),
        ]
      ),
      AppWindowGroup(
        id: "/System/Applications/Utilities/Terminal.app",
        appName: "终端",
        appPath: "/System/Applications/Utilities/Terminal.app",
        windows: [makeWin(401, 40, "zsh", "终端", "/System/Applications/Utilities/Terminal.app")]
      ),
    ]

    var canonicalIDSet: Set<String>?
    for targetRows in [1, 2, 3, 4, 3, 2, 1] {
      let plan = DrawerWindowReflowPlanner.plan(groups: multiGroups, targetRows: targetRows)
      XCTAssertEqual(plan.effectiveRows, targetRows)

      let ids = plan.allMatchedGeometryIDs
      XCTAssertEqual(ids.count, 5, "Duplicate window ID 202 must be deduplicated cleanly")
      XCTAssertEqual(Set(ids).count, ids.count, "matchedGeometryEffect IDs must be strictly unique at rows=\(targetRows)")

      if let canonicalIDSet {
        XCTAssertEqual(Set(ids), canonicalIDSet, "Same stable matchedGeometryEffect ID set must persist across row changes")
      } else {
        canonicalIDSet = Set(ids)
      }

      for i in 0..<plan.groups.count {
        for j in (i + 1)..<plan.groups.count {
          let intersection = plan.groups[i].frame.insetBy(dx: 0.5, dy: 0.5)
            .intersection(plan.groups[j].frame.insetBy(dx: 0.5, dy: 0.5))
          XCTAssertTrue(intersection.isNull || intersection.isEmpty)
        }
      }
    }

    let finderWindows = (1...5).map { idx in
      makeWin(UInt32(500 + idx), 50, "Window \(idx)", "访达", "/System/Library/CoreServices/Finder.app")
    }
    let singleGroup = [
      AppWindowGroup(
        id: "/System/Library/CoreServices/Finder.app",
        appName: "访达",
        appPath: "/System/Library/CoreServices/Finder.app",
        windows: finderWindows
      ),
    ]

    for targetRows in [1, 2, 3] {
      let plan = DrawerWindowReflowPlanner.plan(groups: singleGroup, targetRows: targetRows)
      XCTAssertEqual(plan.effectiveRows, targetRows)
      XCTAssertEqual(plan.groups.count, 1)
      XCTAssertEqual(plan.groups[0].internalRows, targetRows)

      let ids = plan.allMatchedGeometryIDs
      XCTAssertEqual(ids.count, 5)
      XCTAssertEqual(Set(ids).count, 5)

      let occupiedRows = Set(plan.groups[0].windows.map(\.globalRowIndex))
      XCTAssertEqual(occupiedRows, Set(0..<targetRows))
    }
  }

  @MainActor
  func testMajors3And4And6And7DrawerPullDecayContainerOrientationStableGroupIDAndZeroDragRecompute() {
    // Major 4: Drawer orientation follows container / proxy geometry (never UIScreen physical bounds),
    // keeping iPad Split View / Stage Manager portrait windows portrait even at 0.45 peek height.
    XCTAssertFalse(
      AppLibrarySheetView.isLandscapeContainer(
        containerSize: CGSize(width: 375, height: 900),
        sheetProxySize: CGSize(width: 375, height: 405)
      )
    )
    XCTAssertTrue(
      AppLibrarySheetView.isLandscapeContainer(
        containerSize: CGSize(width: 874, height: 402),
        sheetProxySize: CGSize(width: 850, height: 390)
      )
    )
    XCTAssertTrue(
      AppLibrarySheetView.isLandscapeContainer(
        containerSize: .zero,
        sheetProxySize: CGSize(width: 720, height: 402)
      )
    )
    XCTAssertFalse(
      AppLibrarySheetView.isLandscapeContainer(
        containerSize: .zero,
        sheetProxySize: CGSize(width: 402, height: 802)
      )
    )

    // Major 6: Group card scroll identity uses stable group ID instead of shifting array index.
    XCTAssertEqual(
      AppLibrarySheetView.windowGroupScrollID(for: "/Applications/Safari.app"),
      "secondaryGroup_/Applications/Safari.app"
    )

    // Major 3: Over-large rubber-band pull decays back to 0 once fraction settles at resting .large (>= 0.92, velocity ≈ 0).
    let box = DrawerLiveMetricsBox()
    let t0 = ContinuousClock.now
    box.resetForDetentChange(stage: .large, now: t0)
    var rows = box.ingestSheetSample(
      fraction: 0.93,
      visibleHeight: 813,
      windowHeight: 874,
      currentActiveRows: 2,
      now: t0 + .milliseconds(500)
    )
    XCTAssertEqual(rows, 2)
    XCTAssertEqual(box.overLargePull, 0, accuracy: 0.001)

    // Overshoot pull beyond resting .large expands to 3 rows temporarily
    rows = box.ingestSheetSample(
      fraction: 0.965,
      visibleHeight: 842,
      windowHeight: 874,
      currentActiveRows: rows,
      now: t0 + .milliseconds(540)
    )
    XCTAssertGreaterThan(box.overLargePull, 100)
    XCTAssertEqual(rows, 3)

    // Settling back to resting .large on Dynamic Island iPhone 17 (802 / 874 = 0.91762) with velocity ≈ 0 decays overLargePull to 0 and restores 2 rows
    for step in 1...5 {
      rows = box.ingestSheetSample(
        fraction: 802.0 / 874.0,
        visibleHeight: 802,
        windowHeight: 874,
        currentActiveRows: rows,
        now: t0 + .milliseconds(540 + step * 120)
      )
    }
    XCTAssertEqual(box.overLargePull, 0, accuracy: 0.001)
    XCTAssertEqual(rows, 2)
    // Grabber tap at resting .large now expands cleanly instead of mis-routing into collapse
    XCTAssertTrue(box.toggleGrabberOverLargePull())

    // Major 7: 40 intra-row drag ticks in DrawerLiveMetricsBox produce zero catalog rebuilds
    box.resetForDetentChange(stage: .peek, now: t0)
    let buildsBeforeDrag = box.catalogBuildCount
    var dragRows = 1
    for step in 0..<40 {
      let f = 0.45 + CGFloat(step) * (0.35 / 40.0) // 0.45 -> 0.80 (all within 1-row band < 746pt)
      let h = 874.0 * f
      dragRows = box.ingestSheetSample(
        fraction: f,
        visibleHeight: h,
        windowHeight: 874,
        currentActiveRows: dragRows,
        now: t0 + .milliseconds(step * 16)
      )
      XCTAssertEqual(dragRows, 1)
    }
    XCTAssertEqual(box.catalogBuildCount, buildsBeforeDrag)
  }

  @MainActor
  func testM511PortraitRendersGroupHeadersWhileLandscapeHidesGroupHeadersAndStripsBadges() throws {
    // 1. Pure layout specification assertions (portrait vs landscape)
    let portraitSpec = AppLibraryLayoutSpec.resolve(
      isLandscape: false,
      availableContentWidth: 370,
      hasActiveTouchBar: true
    )
    XCTAssertTrue(portraitSpec.showsWindowGroupHeaders)
    XCTAssertTrue(portraitSpec.showsBottomSearchBar)
    XCTAssertFalse(portraitSpec.showsWindowRunningBadge)
    XCTAssertFalse(portraitSpec.showsNoLivePreviewLabel)
    XCTAssertEqual(portraitSpec.allAppsColumns, 4)
    XCTAssertEqual(DrawerWindowReflowPlanner.groupHorizontalSpacing, 12, accuracy: 0.001)
    XCTAssertEqual(AppLibraryWindowCardSpec.aspectRatio, 1.6, accuracy: 0.001)
    XCTAssertEqual(AppLibraryWindowCardSpec.cornerRadius, 8, accuracy: 0.001)
    XCTAssertEqual(AppLibraryWindowCardSpec.borderPixelWidth, 1, accuracy: 0.001)
    XCTAssertEqual(AppLibraryWindowCardSpec.titleFontSize, 11, accuracy: 0.001)
    XCTAssertEqual(AppLibraryWindowCardSpec.cardToTitleSpacing, 6, accuracy: 0.001)
    XCTAssertEqual(AppLibraryWindowCardSpec.primaryTitleWhiteLevel, 0.92, accuracy: 0.0001)
    var titleWhite: CGFloat = 0
    var titleAlpha: CGFloat = 0
    XCTAssertTrue(AppLibraryWindowCardSpec.primaryTitleUIColor.getWhite(&titleWhite, alpha: &titleAlpha))
    XCTAssertEqual(titleWhite, 0.92, accuracy: 0.0001)
    XCTAssertEqual(titleAlpha, 1.0, accuracy: 0.0001)
    XCTAssertEqual(AppLibraryLayoutSpec.landscapeAllAppsTitleFontSize, 9.5, accuracy: 0.001)
    XCTAssertEqual(AppLibraryWindowCardSpec.placeholderWhiteChannel, 242.0 / 255.0, accuracy: 0.0001)
    XCTAssertEqual(AppLibraryWindowCardSpec.placeholderCardOpacity, 0.92, accuracy: 0.0001)
    XCTAssertEqual(AppLibraryWindowCardSpec.placeholderCardCornerRadius, 8, accuracy: 0.001)
    XCTAssertEqual(AppLibraryWindowCardSpec.placeholderTopLeadingIconSize, 16, accuracy: 0.001)
    XCTAssertEqual(AppLibraryWindowCardSpec.placeholderTopLeadingInset, 8, accuracy: 0.001)

    // Compact-width landscape (< 1000pt, e.g. iPhone 17 874x402 -> leftPeek 111pt, full-bleed drawer 763pt, content 669pt):
    // Unified 3-column horizontal layout (35% / 21% / 44%): 2-col near-square (1.1:1) Windows | 2-col Dock | 3-col All Apps,
    // NO group shell/headers, strictly 3-button right rail [.close, .search, .more] (NEVER `操作`).
    let iPhoneDrawerW = DrawerAxis.trailingPanelWidth(screenWidth: 874)
    let iPhoneContentW = iPhoneDrawerW - AppLibraryLayoutSpec.landscapeCompactLeadingPadding - DrawerAxis.trailingRailStripWidth
    let iPhoneNetCols = iPhoneContentW - AppLibraryLayoutSpec.landscapeCompactColumnSpacing * 2
    let compactLandscapeNoTB = AppLibraryLayoutSpec.resolve(
      isLandscape: true,
      availableContentWidth: iPhoneContentW,
      hasActiveTouchBar: false,
      screenWidth: 874
    )
    XCTAssertEqual(compactLandscapeNoTB.axis, .trailing)
    XCTAssertTrue(compactLandscapeNoTB.isCompactLandscapeWidth)
    XCTAssertFalse(compactLandscapeNoTB.isCompactTrailingSingleColumn)
    XCTAssertFalse(compactLandscapeNoTB.showsWindowGroupHeaders)
    XCTAssertFalse(compactLandscapeNoTB.showsBottomSearchBar)
    XCTAssertFalse(compactLandscapeNoTB.showsWindowRunningBadge)
    XCTAssertFalse(compactLandscapeNoTB.showsNoLivePreviewLabel)
    XCTAssertEqual(compactLandscapeNoTB.allAppsColumns, 3)
    XCTAssertEqual(compactLandscapeNoTB.landscapeDockGridColumns, 2)
    XCTAssertEqual(compactLandscapeNoTB.landscapeWindowAspectRatio, 1.10, accuracy: 0.01)
    XCTAssertEqual(compactLandscapeNoTB.landscapeWindowsColumnWidth / iPhoneNetCols, 0.35, accuracy: 0.01)
    XCTAssertEqual(compactLandscapeNoTB.landscapeDockColumnWidth / iPhoneNetCols, 0.21, accuracy: 0.01)
    XCTAssertEqual(compactLandscapeNoTB.landscapeAllAppsColumnWidth / iPhoneNetCols, 0.44, accuracy: 0.01)
    XCTAssertEqual(compactLandscapeNoTB.landscapeRailItems, [.close, .search, .more])

    // Regular-width landscape (>= 1000pt, e.g. iPad Pro 11" 1210x834 -> leftPeek 38pt, drawer 1172pt, content 1074pt, netCols 1034pt):
    // 3-column official 40% / 15% / 45% layout, flat 2-col Windows (>= 2*150+8 = 308pt), 2-col Dock, 8-col All Apps
    XCTAssertEqual(AppLibraryLayoutSpec.landscapeWindowsWeight, 0.40, accuracy: 0.0001)
    XCTAssertEqual(AppLibraryLayoutSpec.landscapeDockWeight, 0.15, accuracy: 0.0001)
    XCTAssertEqual(AppLibraryLayoutSpec.landscapeAllAppsWeight, 0.45, accuracy: 0.0001)

    let iPadDrawerW = DrawerAxis.trailingPanelWidth(screenWidth: 1210)
    let iPadContentW = iPadDrawerW - AppLibraryLayoutSpec.landscapeHorizontalPadding - DrawerAxis.trailingRailStripWidth
    let netCols1210 = iPadContentW - AppLibraryLayoutSpec.landscapeColumnSpacing * 2
    let regularLandscapeNoTB = AppLibraryLayoutSpec.resolve(
      isLandscape: true,
      availableContentWidth: iPadContentW,
      hasActiveTouchBar: false,
      screenWidth: 1210
    )
    XCTAssertEqual(regularLandscapeNoTB.axis, .trailing)
    XCTAssertFalse(regularLandscapeNoTB.isCompactLandscapeWidth)
    XCTAssertFalse(regularLandscapeNoTB.isCompactTrailingSingleColumn)
    XCTAssertFalse(regularLandscapeNoTB.showsWindowGroupHeaders)
    XCTAssertFalse(regularLandscapeNoTB.showsBottomSearchBar)
    XCTAssertEqual(regularLandscapeNoTB.allAppsColumns, 8)
    XCTAssertEqual(regularLandscapeNoTB.landscapeDockGridColumns, 2)
    XCTAssertEqual(regularLandscapeNoTB.landscapeWindowsColumnWidth / netCols1210, 0.40, accuracy: 0.01)
    XCTAssertEqual(regularLandscapeNoTB.landscapeDockColumnWidth / netCols1210, 0.15, accuracy: 0.01)
    XCTAssertEqual(regularLandscapeNoTB.landscapeAllAppsColumnWidth / netCols1210, 0.45, accuracy: 0.01)
    XCTAssertGreaterThanOrEqual(regularLandscapeNoTB.landscapeWindowsColumnWidth, 308)
    XCTAssertGreaterThanOrEqual(regularLandscapeNoTB.landscapeAllAppsColumnWidth, 422)
    XCTAssertEqual(regularLandscapeNoTB.landscapeRailItems, [.close, .search, .more])

    // Even at the 1000pt regularWidth lower boundary, 2x150+8 (308pt) fits cleanly inside the 40% Windows column
    let minRegularDrawerW = DrawerAxis.trailingPanelWidth(screenWidth: 1000)
    let minRegularSpec = AppLibraryLayoutSpec.resolve(
      isLandscape: true,
      availableContentWidth: minRegularDrawerW - AppLibraryLayoutSpec.landscapeHorizontalPadding - DrawerAxis.trailingRailStripWidth,
      hasActiveTouchBar: false,
      screenWidth: 1000
    )
    XCTAssertGreaterThanOrEqual(minRegularSpec.landscapeWindowsColumnWidth, 308)
    XCTAssertTrue((6...8).contains(minRegularSpec.allAppsColumns))

    // Official landscape App Library right rail NEVER renders `操作` (even if underlying Mac app has Touch Bar items)
    let landscapeWithTB = AppLibraryLayoutSpec.resolve(
      isLandscape: true,
      availableContentWidth: iPadContentW,
      hasActiveTouchBar: true,
      screenWidth: 1210
    )
    XCTAssertEqual(landscapeWithTB.landscapeRailItems, [.close, .search, .more])

    // Pure-black trailing drawer enforces dark UIUserInterfaceStyle, axis-only corner masking, and hides grey blur bleed
    let nearBlackGlass = NearBlackDrawerGlassUIView(axis: .trailing, cornerRadius: 24)
    XCTAssertEqual(nearBlackGlass.overrideUserInterfaceStyle, .dark)
    XCTAssertEqual(nearBlackGlass.blurView.overrideUserInterfaceStyle, .dark)
    XCTAssertTrue(nearBlackGlass.blurView.isHidden)
    XCTAssertEqual(nearBlackGlass.darkTintOverlay.backgroundColor, UIColor.black)
    XCTAssertEqual(nearBlackGlass.layer.maskedCorners, [.layerMinXMinYCorner, .layerMinXMaxYCorner])

    // Dock chunking: 14 Dock apps -> 3 pages of [6, 6, 2] in portrait
    let pages = AppLibrarySheetView.chunkPages(Array(0..<14), pageSize: AppLibraryLayoutSpec.portraitDockPageSize)
    XCTAssertEqual(pages.map(\.count), [6, 6, 2])

    // 2. Real UIHostingController view-hierarchy verification for Portrait vs Landscape
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilM511Drawer-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.m511.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let session = PinnaceSessionClient(identity: identity, trustedStore: store)
    session.setStateForTesting(.streaming, activeHostKey: "host-m511")
    session.handleControlResponseForTesting(
      .launcher(
        contents: LauncherContents(
          windows: [
            LauncherWindow(
              id: 9101,
              pid: 91,
              title: "下载",
              appName: "GroupHeaderProbeApp",
              appPath: "/Applications/GroupHeaderProbe.app",
              width: 1440,
              height: 900
            ),
            LauncherWindow(
              id: 9102,
              pid: 91,
              title: "OneDrive",
              appName: "GroupHeaderProbeApp",
              appPath: "/Applications/GroupHeaderProbe.app",
              width: 1440,
              height: 900
            ),
          ],
          dock: (1...8).map { idx in
            DockApp(
              path: "/Applications/DockApp\(idx).app",
              name: "DockApp\(idx)",
              isRunning: idx % 2 == 0,
              badge: idx == 5 ? "121" : nil
            )
          },
          apps: [
            LauncherApp(path: "/Applications/Safari.app", name: "Safari", fileName: "Safari"),
            LauncherApp(path: "/System/Applications/Notes.app", name: "备忘录", fileName: "Notes"),
          ],
          notice: nil
        )
      )
    )

    func collectStringsAndAccessibilityIDs(in root: UIView) -> (texts: Set<String>, ids: Set<String>) {
      var texts = Set<String>()
      var ids = Set<String>()
      func walk(_ view: UIView) {
        if let id = view.accessibilityIdentifier, !id.isEmpty {
          ids.insert(id)
        }
        if let label = view.accessibilityLabel, !label.isEmpty {
          texts.insert(label)
        }
        if let uiLabel = view as? UILabel, let t = uiLabel.text, !t.isEmpty {
          texts.insert(t)
        }
        if let tf = view as? UITextField {
          if let p = tf.placeholder, !p.isEmpty {
            texts.insert(p)
          }
          if let t = tf.text, !t.isEmpty {
            texts.insert(t)
          }
        }
        for sub in view.subviews {
          walk(sub)
        }
      }
      walk(root)
      return (texts, ids)
    }

    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let hostWindow = UIWindow(windowScene: scene)
    defer {
      hostWindow.rootViewController = nil
      hostWindow.isHidden = true
    }

    // 2a. Portrait render (402x874): MUST render App group header ("GroupHeaderProbeApp 2"), window titles,
    // bottom search field ("搜索应用和窗口"), and ZERO "运行中" / "无实时预览" labels.
    var portraitSnapshot = AppLibraryRenderedSnapshot()
    hostWindow.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    let portraitVC = UIHostingController(
      rootView: AppLibrarySheetView(
        session: session,
        isPresented: .constant(true),
        selectedDetent: .constant(.large),
        containerSize: CGSize(width: 402, height: 874),
        settings: AppSettings(),
        onRenderedSnapshotChanged: { portraitSnapshot = $0 }
      )
    )
    hostWindow.rootViewController = portraitVC
    hostWindow.isHidden = false
    portraitVC.view.frame = hostWindow.bounds
    hostWindow.layoutIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.08))
    hostWindow.layoutIfNeeded()

    let portraitCollected = collectStringsAndAccessibilityIDs(in: portraitVC.view)
    let portraitJoined = portraitCollected.texts.joined(separator: " | ")
    XCTAssertEqual(portraitSnapshot.renderedGroupHeaders, ["GroupHeaderProbeApp 2"])
    XCTAssertEqual(Set(portraitSnapshot.renderedWindowTitles), Set(["下载", "OneDrive"]))
    XCTAssertTrue(portraitSnapshot.hasBottomSearchBar)
    XCTAssertTrue(portraitSnapshot.renderedLandscapeRailItems.isEmpty)
    XCTAssertTrue(portraitSnapshot.renderedBadgeTexts.isEmpty)
    XCTAssertTrue(portraitSnapshot.renderedPlaceholderTexts.isEmpty)
    XCTAssertTrue(
      portraitJoined.contains("搜索应用和窗口"),
      "Portrait drawer must mount its bottom UITextField search bar"
    )
    XCTAssertFalse(portraitJoined.contains("运行中"), "Portrait window card must not render '运行中' badge")
    XCTAssertFalse(portraitJoined.contains("无实时预览"), "Portrait placeholder must not render '无实时预览' label")

    // 2b. Landscape render (874x402): MUST NOT render App group headers (renderedGroupHeaders == []),
    // MUST render flat window titles ("下载", "OneDrive") and right rail [.close, .search, .more],
    // and MUST NOT render bottom search bar or badges.
    var landscapeSnapshot = AppLibraryRenderedSnapshot()
    hostWindow.frame = CGRect(x: 0, y: 0, width: 874, height: 402)
    let landscapeVC = UIHostingController(
      rootView: AppLibrarySheetView(
        session: session,
        isPresented: .constant(true),
        selectedDetent: .constant(.large),
        containerSize: CGSize(width: 874, height: 402),
        settings: AppSettings(),
        onRenderedSnapshotChanged: { landscapeSnapshot = $0 }
      )
    )
    hostWindow.rootViewController = landscapeVC
    landscapeVC.view.frame = hostWindow.bounds
    hostWindow.layoutIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.08))
    hostWindow.layoutIfNeeded()

    let landscapeCollected = collectStringsAndAccessibilityIDs(in: landscapeVC.view)
    let landscapeJoined = landscapeCollected.texts.joined(separator: " | ")
    XCTAssertTrue(
      landscapeSnapshot.renderedGroupHeaders.isEmpty,
      "Compact landscape (.trailing) must NOT render App group shells or group headers"
    )
    XCTAssertEqual(Set(landscapeSnapshot.renderedWindowTitles), Set(["下载", "OneDrive"]))
    XCTAssertFalse(landscapeSnapshot.hasBottomSearchBar)
    XCTAssertEqual(landscapeSnapshot.renderedLandscapeRailItems, [.close, .search, .more])
    XCTAssertFalse(
      landscapeJoined.contains("搜索应用和窗口"),
      "Landscape drawer must not mount bottom UITextField search bar when search mode is inactive"
    )
    XCTAssertFalse(landscapeJoined.contains("运行中"), "Landscape window card must not render '运行中' badge")
    XCTAssertFalse(landscapeJoined.contains("无实时预览"), "Landscape placeholder must not render '无实时预览' label")

    // 2c. Regular iPad Landscape render (1210x834, >= 1000pt): 3-column layout with flat 2-col Windows (NO group headers)
    var iPadLandscapeSnapshot = AppLibraryRenderedSnapshot()
    hostWindow.frame = CGRect(x: 0, y: 0, width: 1210, height: 834)
    let iPadLandscapeVC = UIHostingController(
      rootView: AppLibrarySheetView(
        session: session,
        isPresented: .constant(true),
        selectedDetent: .constant(.large),
        containerSize: CGSize(width: 1210, height: 834),
        settings: AppSettings(),
        onRenderedSnapshotChanged: { iPadLandscapeSnapshot = $0 }
      )
    )
    hostWindow.rootViewController = iPadLandscapeVC
    iPadLandscapeVC.view.frame = hostWindow.bounds
    hostWindow.layoutIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.08))
    hostWindow.layoutIfNeeded()

    XCTAssertTrue(
      iPadLandscapeSnapshot.renderedGroupHeaders.isEmpty,
      "Regular iPad landscape (.trailing) 3-column drawer must NOT render App group shells or group headers"
    )
    XCTAssertEqual(Set(iPadLandscapeSnapshot.renderedWindowTitles), Set(["下载", "OneDrive"]))
    XCTAssertFalse(iPadLandscapeSnapshot.hasBottomSearchBar)
    XCTAssertEqual(iPadLandscapeSnapshot.renderedLandscapeRailItems, [.close, .search, .more])
  }

  func testPlanAPortraitAspectWidthsGroupOrderingDockSpecsAndFollowFingerSearchSlide() {
    // 1. Fixed 94pt card height + true aspect-ratio width rounded to 0.5pt (16:10 -> 150.5pt, 16:9 -> 167.0pt), 8pt card gap, 12pt group gap
    XCTAssertEqual(DrawerWindowReflowPlanner.cardThumbHeight, 94, accuracy: 0.001)
    XCTAssertEqual(DrawerWindowReflowPlanner.tileHorizontalSpacing, 8, accuracy: 0.001)
    XCTAssertEqual(DrawerWindowReflowPlanner.groupHorizontalSpacing, 12, accuracy: 0.001)

    let win16x10 = LauncherWindow(id: 1, pid: 10, title: "16:10", appName: "访达", appPath: "/Finder.app", width: 1440, height: 900)
    let win16x9 = LauncherWindow(id: 2, pid: 10, title: "16:9", appName: "访达", appPath: "/Finder.app", width: 1920, height: 1080)
    XCTAssertEqual(DrawerWindowReflowPlanner.tileWidth(for: win16x10), 150.5, accuracy: 0.001)
    XCTAssertEqual(DrawerWindowReflowPlanner.tileWidth(for: win16x9), 167.0, accuracy: 0.001)

    // 2. Multi-window groups sort first by descending windowCount, then active session app, then recency
    let contents = LauncherContents(
      windows: [
        LauncherWindow(id: 10, pid: 1, title: "Safari 页", appName: "Safari", appPath: "/Applications/Safari.app", width: 1440, height: 900),
        LauncherWindow(id: 20, pid: 2, title: "QQ 1", appName: "QQ", appPath: "/Applications/QQ.app", width: 800, height: 600),
        LauncherWindow(id: 21, pid: 2, title: "QQ 2", appName: "QQ", appPath: "/Applications/QQ.app", width: 800, height: 600),
        LauncherWindow(id: 30, pid: 3, title: "下载", appName: "访达", appPath: "/Finder.app", width: 1440, height: 900),
        LauncherWindow(id: 31, pid: 3, title: "OneDrive", appName: "访达", appPath: "/Finder.app", width: 420, height: 700),
        LauncherWindow(id: 32, pid: 3, title: "文稿", appName: "访达", appPath: "/Finder.app", width: 1440, height: 900),
      ],
      dock: [],
      apps: [],
      notice: nil
    )
    let catalog = AppLibraryCatalog.build(from: contents, activeWindowID: 10, activeAppPath: "/Applications/Safari.app", showsWindow: true)
    let orderedGroups = catalog.filteredWindowGroups(query: "")
    XCTAssertEqual(orderedGroups.map(\.headerTitle), ["访达 3", "QQ 2", "Safari"])

    // 3. Official Dock & All Apps specs (77pt height, 20pt corner, 14pt side pad, 11pt gap, exact 6 icons with zero 7th bleed; All Apps 60pt/14pt/11pt)
    XCTAssertEqual(AppLibraryLayoutSpec.portraitDockContainerHeight, 77, accuracy: 0.001)
    XCTAssertEqual(AppLibraryLayoutSpec.portraitDockCornerRadius, 20, accuracy: 0.001)
    XCTAssertEqual(AppLibraryLayoutSpec.portraitDockHorizontalPadding, 14, accuracy: 0.001)
    XCTAssertEqual(AppLibraryLayoutSpec.portraitDockIconSpacing, 11, accuracy: 0.001)
    XCTAssertFalse(AppLibraryLayoutSpec.showsDockPaginationDots)
    XCTAssertEqual(AppLibraryLayoutSpec.portraitAllAppsIconSize, 60, accuracy: 0.001)
    XCTAssertEqual(AppLibraryLayoutSpec.portraitAllAppsIconCornerRadius, 14, accuracy: 0.001)
    XCTAssertEqual(AppLibraryLayoutSpec.portraitAllAppsTitleFontSize, 11, accuracy: 0.001)

    for containerWidth: CGFloat in [320, 342, 370, 402, 500] {
      let innerViewport = AppLibraryLayoutSpec.portraitDockInnerViewportWidth(containerWidth: containerWidth)
      let iconSize = AppLibraryLayoutSpec.portraitDockIconSize(containerWidth: containerWidth)
      let spacing = AppLibraryLayoutSpec.portraitDockResolvedSpacing(containerWidth: containerWidth)
      let sixIconsSpan = iconSize * 6 + spacing * 5
      XCTAssertEqual(sixIconsSpan, innerViewport, accuracy: 0.01, "Exact 6 icons must fill inner viewport at width=\(containerWidth)")
      let seventhIconMinX = sixIconsSpan + spacing
      let clippedScrollWidth = innerViewport + 4 // 4pt trailing badge allowance
      XCTAssertGreaterThan(
        seventhIconMinX,
        clippedScrollWidth + 6.5,
        "7th Dock icon must start strictly outside the clipped Dock ScrollView viewport at width=\(containerWidth)"
      )
    }

    // 4. Portrait peek (0.45) hides search bar & .large reveals it; landscape (.trailing) has NO middle detent so search key is always present
    let portraitPeek = AppLibraryLayoutSpec.resolve(isLandscape: false, availableContentWidth: 370, hasActiveTouchBar: false, stage: .peek)
    let portraitLarge = AppLibraryLayoutSpec.resolve(isLandscape: false, availableContentWidth: 370, hasActiveTouchBar: false, stage: .large)
    XCTAssertFalse(portraitPeek.showsBottomSearchBar)
    XCTAssertTrue(portraitLarge.showsBottomSearchBar)

    let landscapeOpenFromPeek = AppLibraryLayoutSpec.resolve(isLandscape: true, availableContentWidth: 669, hasActiveTouchBar: true, stage: .peek, screenWidth: 874)
    let landscapeLarge = AppLibraryLayoutSpec.resolve(isLandscape: true, availableContentWidth: 669, hasActiveTouchBar: true, stage: .large, screenWidth: 874)
    XCTAssertEqual(landscapeOpenFromPeek.stage, .large)
    XCTAssertEqual(landscapeOpenFromPeek.landscapeRailItems, [.close, .search, .more])
    XCTAssertEqual(landscapeLarge.landscapeRailItems, [.close, .search, .more])

    // At peek (0.45): progress = 0, translationY = full (barHeight + safeArea = 80pt), opacity = 0
    let p0 = AppLibraryLayoutSpec.searchChromeProgress(forSheetFraction: 0.45)
    XCTAssertEqual(p0, 0, accuracy: 0.0001)
    XCTAssertEqual(AppLibraryLayoutSpec.searchChromeTranslationY(forProgress: p0, barHeight: 54, bottomSafeArea: 26), 80, accuracy: 0.001)
    XCTAssertEqual(AppLibraryLayoutSpec.searchChromeOpacity(forProgress: p0), 0, accuracy: 0.001)

    // At 15% travel: opacity = 0.5; at 30% travel: opacity = 1.0 solid; at 50% travel: half emerged (40pt) & solid opacity 1.0
    XCTAssertEqual(AppLibraryLayoutSpec.searchChromeOpacity(forProgress: 0.15), 0.5, accuracy: 0.001)
    XCTAssertEqual(AppLibraryLayoutSpec.searchChromeOpacity(forProgress: 0.30), 1.0, accuracy: 0.001)
    let midFraction = (DockSheetDetentStage.peekFraction + AppLibraryLayoutSpec.searchChromeLargeRestingFraction) * 0.5
    let pMid = AppLibraryLayoutSpec.searchChromeProgress(forSheetFraction: midFraction)
    XCTAssertEqual(pMid, 0.5, accuracy: 0.001)
    XCTAssertEqual(AppLibraryLayoutSpec.searchChromeTranslationY(forProgress: pMid, barHeight: 54, bottomSafeArea: 26), 40, accuracy: 0.001)
    XCTAssertEqual(AppLibraryLayoutSpec.searchChromeOpacity(forProgress: pMid), 1.0, accuracy: 0.001)

    // At resting .large (802 / 874 = 0.9176 on Dynamic Island iPhone 17): progress = 1.0, translationY = 0, opacity = 1.0
    let pLarge = AppLibraryLayoutSpec.searchChromeProgress(forSheetFraction: 802.0 / 874.0)
    XCTAssertEqual(pLarge, 1.0, accuracy: 0.0001)
    XCTAssertEqual(AppLibraryLayoutSpec.searchChromeTranslationY(forProgress: pLarge, barHeight: 54, bottomSafeArea: 26), 0, accuracy: 0.001)
    XCTAssertEqual(AppLibraryLayoutSpec.searchChromeOpacity(forProgress: pLarge), 1.0, accuracy: 0.001)
  }

  @MainActor
  func testAutoOpenLargeDrawerOncePerConnectionCooldownAndIsomorphicSkeletonReduceMotion() throws {
    // 1. AutoOpenDrawerGate lifecycle: waits for firstSample + mask clear, fires once per connection, 3s manual-dismiss cooldown
    var gate = AutoOpenDrawerGate()
    let t0 = ContinuousClock.now

    // Before firstSample or while mask is visible -> must NOT auto-open
    XCTAssertFalse(
      gate.evaluateShouldAutoOpen(
        connectionEpoch: 1,
        isStreaming: true,
        hasFirstSampleRendered: false,
        isMaskVisible: false,
        isScreenLocked: false,
        isDrawerPresented: false,
        now: t0
      )
    )
    XCTAssertFalse(
      gate.evaluateShouldAutoOpen(
        connectionEpoch: 1,
        isStreaming: true,
        hasFirstSampleRendered: true,
        isMaskVisible: true,
        isScreenLocked: false,
        isDrawerPresented: false,
        now: t0 + .milliseconds(200)
      )
    )

    // First sample rendered + mask cleared -> auto-opens ONCE
    XCTAssertTrue(
      gate.evaluateShouldAutoOpen(
        connectionEpoch: 1,
        isStreaming: true,
        hasFirstSampleRendered: true,
        isMaskVisible: false,
        isScreenLocked: false,
        isDrawerPresented: false,
        now: t0 + .milliseconds(350)
      )
    )

    // Same connectionEpoch (mid-session reconnect or rotation reconfiguration) -> NEVER re-opens
    gate.recordManualDismiss(now: t0 + .seconds(1))
    XCTAssertFalse(
      gate.evaluateShouldAutoOpen(
        connectionEpoch: 1,
        isStreaming: true,
        hasFirstSampleRendered: true,
        isMaskVisible: false,
        isScreenLocked: false,
        isDrawerPresented: false,
        now: t0 + .seconds(10)
      )
    )

    // User disconnects & reconnects (epoch 2) within < 3s of manual dismiss -> held back until 3s cooldown expires
    let dismissAt = t0 + .seconds(20)
    gate.recordManualDismiss(now: dismissAt)
    gate.syncConnectionEpoch(0)
    XCTAssertFalse(
      gate.evaluateShouldAutoOpen(
        connectionEpoch: 2,
        isStreaming: true,
        hasFirstSampleRendered: true,
        isMaskVisible: false,
        isScreenLocked: false,
        isDrawerPresented: false,
        now: dismissAt + .seconds(2)
      )
    )
    // Past 3s cooldown on new user connection epoch 2 -> auto-opens cleanly once
    XCTAssertTrue(
      gate.evaluateShouldAutoOpen(
        connectionEpoch: 2,
        isStreaming: true,
        hasFirstSampleRendered: true,
        isMaskVisible: false,
        isScreenLocked: false,
        isDrawerPresented: false,
        now: dismissAt + .milliseconds(3100)
      )
    )

    // 2. DrawerSkeletonStateMachine: 300ms minimum hold, 3s timeout -> "加载失败，点此重试", retry cycle
    var skel = DrawerSkeletonStateMachine(hasInitialData: false, now: t0)
    XCTAssertEqual(skel.phase, .skeleton)
    XCTAssertNil(skel.remainingHoldBeforeReveal(hasData: false, now: t0 + .milliseconds(100)))

    // Data arrives at +80ms (< 300ms) -> holds for remaining 220ms to avoid flash
    let remaining = try XCTUnwrap(skel.remainingHoldBeforeReveal(hasData: true, now: t0 + .milliseconds(80)))
    XCTAssertGreaterThan(remaining, .milliseconds(200))
    XCTAssertEqual(skel.remainingHoldBeforeReveal(hasData: true, now: t0 + .milliseconds(305)), .zero)

    // Timeout after 3s without data -> transitions to .failed ("加载失败，点此重试")
    skel.beginLoading(now: t0)
    XCTAssertFalse(skel.evaluateTimeout(hasData: false, now: t0 + .milliseconds(2900)))
    XCTAssertTrue(skel.evaluateTimeout(hasData: false, now: t0 + .seconds(3)))
    XCTAssertEqual(skel.phase, .failed)
    XCTAssertEqual(DrawerSkeletonVisualSpec.failureRetryText, "加载失败，点此重试")

    // 3. SkeletonBoneUIView CAGradientLayer shimmer (1.2s, -0.3 -> 1.3) vs Reduce Motion (0.6s pulse 0.06 -> 0.10 -> 0.06)
    let normalBone = SkeletonBoneUIView(cornerRadius: 12, reduceMotionOverride: false)
    XCTAssertFalse(normalBone.isUsingReduceMotionPulse)
    XCTAssertEqual(normalBone.layer.cornerRadius, 12, accuracy: 0.001)
    let shimmerAnim = try XCTUnwrap(normalBone.gradientLayer.animation(forKey: SkeletonBoneUIView.shimmerAnimationKey) as? CABasicAnimation)
    XCTAssertEqual(shimmerAnim.duration, 1.2, accuracy: 0.001)
    XCTAssertNil(normalBone.gradientLayer.animation(forKey: SkeletonBoneUIView.pulseAnimationKey))

    normalBone.reduceMotionOverride = true
    XCTAssertTrue(normalBone.isUsingReduceMotionPulse)
    XCTAssertNil(normalBone.gradientLayer.animation(forKey: SkeletonBoneUIView.shimmerAnimationKey))
    let pulseAnim = try XCTUnwrap(normalBone.gradientLayer.animation(forKey: SkeletonBoneUIView.pulseAnimationKey) as? CABasicAnimation)
    XCTAssertEqual(pulseAnim.duration, 0.3, accuracy: 0.001) // 0.3s autoreverses = 0.6s full 0.06 -> 0.10 -> 0.06 cycle
    XCTAssertTrue(pulseAnim.autoreverses)
    XCTAssertEqual((pulseAnim.fromValue as? NSNumber)?.floatValue ?? 0, 0.06, accuracy: 0.001)
    XCTAssertEqual((pulseAnim.toValue as? NSNumber)?.floatValue ?? 0, 0.10, accuracy: 0.001)

    // 4. Live UIHostingController mounts isomorphic skeleton when session.launcher == nil (before fetchLauncher returns)
    let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("VeilSkel-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(service: "com.veil.test.skel.\(UUID().uuidString)", fallbackDirectory: tempDir)
    let emptySession = PinnaceSessionClient(identity: identity, trustedStore: store)
    emptySession.setStateForTesting(.streaming, activeHostKey: "host-skel")

    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let win = UIWindow(windowScene: scene)
    defer {
      win.rootViewController = nil
      win.isHidden = true
    }
    var skelSnapshot = AppLibraryRenderedSnapshot()
    win.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    let vc = UIHostingController(
      rootView: AppLibrarySheetView(
        session: emptySession,
        isPresented: .constant(true),
        selectedDetent: .constant(.large),
        containerSize: CGSize(width: 402, height: 874),
        settings: AppSettings(),
        onRenderedSnapshotChanged: { skelSnapshot = $0 }
      )
    )
    win.rootViewController = vc
    win.isHidden = false
    vc.view.frame = win.bounds
    win.layoutIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.06))
    win.layoutIfNeeded()
    XCTAssertTrue(skelSnapshot.isShowingSkeleton, "Drawer opened before launcher arrives must render isomorphic skeleton")
  }

  func testSettledDetentWindowRowReflowHoldsRowsDuringDragReversalAndReflowsOnlyAfterEightyMillisecondSettle() {
    XCTAssertEqual(DrawerSettledRowController.targetRows(for: .collapsed), 1)
    XCTAssertEqual(DrawerSettledRowController.targetRows(for: .peek), 1)
    XCTAssertEqual(DrawerSettledRowController.targetRows(for: .large), 2)
    XCTAssertEqual(DrawerSettledRowController.positionTolerancePt, 2.0, accuracy: 0.001)
    XCTAssertEqual(DrawerSettledRowController.secondRowFadeInDuration, 0.18, accuracy: 0.001)

    var controller = DrawerSettledRowController()
    let t0 = ContinuousClock.now
    let winH: CGFloat = 874
    var activeRows = 1

    // 1. Upward drag from peek (0.45 -> 0.918) while finger is down (isGestureActive == true):
    // MUST stay 1 row throughout active dragging, even if the user holds stationary at .large height for 160ms!
    for step in 0..<15 {
      let f = 0.45 + CGFloat(step) * ((0.918 - 0.45) / 14.0)
      let emitted = controller.ingestSample(
        fraction: f,
        visibleHeight: winH * f,
        committedStage: .large,
        isGestureActive: true,
        currentRows: activeRows,
        now: t0 + .milliseconds(step * 16)
      )
      XCTAssertNil(emitted, "Must NOT reflow while pan gesture is active (step=\(step))")
    }
    for holdStep in 1...10 {
      let emitted = controller.ingestSample(
        fraction: 802.0 / winH,
        visibleHeight: 802.0,
        committedStage: .large,
        isGestureActive: true,
        currentRows: activeRows,
        now: t0 + .milliseconds(240 + holdStep * 16)
      )
      XCTAssertNil(emitted, "Must NOT reflow even when held still if gesture has not ended")
    }
    XCTAssertEqual(activeRows, 1)

    // 2. Finger lifts (isGestureActive == false) while spring is still moving > 2pt / frame (> 25 pt/s):
    // MUST still hold 1 row until displacement settles within 2pt for >= 80ms.
    let releaseAt = t0 + .milliseconds(420)
    XCTAssertNil(
      controller.ingestSample(
        fraction: 790.0 / winH,
        visibleHeight: 790.0,
        committedStage: .large,
        isGestureActive: false,
        currentRows: activeRows,
        now: releaseAt
      )
    )
    XCTAssertNil(
      controller.ingestSample(
        fraction: 802.0 / winH,
        visibleHeight: 802.0,
        committedStage: .large,
        isGestureActive: false,
        currentRows: activeRows,
        now: releaseAt + .milliseconds(16)
      ),
      "High arrival velocity (12pt / 16ms = 750pt/s) must not start settled dwell prematurely"
    )

    // First low-velocity frame at 802.0pt starts the 80ms dwell anchor (t_anchor = releaseAt + 32ms)
    let anchorStart = releaseAt + .milliseconds(32)
    XCTAssertNil(
      controller.ingestSample(
        fraction: 802.0 / winH,
        visibleHeight: 802.0,
        committedStage: .large,
        isGestureActive: false,
        currentRows: activeRows,
        now: anchorStart
      )
    )
    // At +64ms (< 80ms) within <= 2pt tolerance (802.3pt): still holding 1 row
    XCTAssertNil(
      controller.ingestSample(
        fraction: 802.3 / winH,
        visibleHeight: 802.3,
        committedStage: .large,
        isGestureActive: false,
        currentRows: activeRows,
        now: anchorStart + .milliseconds(64)
      )
    )
    // At +80ms within <= 2pt tolerance (802.1pt): settles and emits 2 rows!
    let settledToTwo = controller.ingestSample(
      fraction: 802.1 / winH,
      visibleHeight: 802.1,
      committedStage: .large,
      isGestureActive: false,
      currentRows: activeRows,
      now: anchorStart + .milliseconds(80)
    )
    XCTAssertEqual(settledToTwo, 2)
    activeRows = settledToTwo ?? activeRows

    // 3. Mid-drag reversal from .large (2 rows) down to 0.62 and back to .large:
    // MUST stay 2 rows during drag AND never emit any reflow upon returning to .large!
    let revStart = anchorStart + .milliseconds(300)
    for (idx, frac) in [0.85, 0.72, 0.62, 0.74, 0.89, 802.0 / winH].enumerated() {
      let emitted = controller.ingestSample(
        fraction: frac,
        visibleHeight: winH * frac,
        committedStage: idx < 3 ? .peek : .large,
        isGestureActive: idx < 5,
        currentRows: activeRows,
        now: revStart + .milliseconds(idx * 24)
      )
      XCTAssertNil(emitted, "Mid-drag reversal must keep 2 rows without collapsing")
    }
    for dwell in 1...6 {
      XCTAssertNil(
        controller.ingestSample(
          fraction: 802.0 / winH,
          visibleHeight: 802.0,
          committedStage: .large,
          isGestureActive: false,
          currentRows: activeRows,
          now: revStart + .milliseconds(150 + dwell * 20)
        )
      )
    }
    XCTAssertEqual(activeRows, 2)

    // 4. Full downward drag from .large (2 rows) back to .peek (0.45 = 393.3pt):
    // MUST hold 2 rows throughout downward drag and spring flight, collapsing to 1 row ONLY after 80ms settled at .peek!
    let downStart = revStart + .milliseconds(400)
    for (idx, frac) in [0.82, 0.68, 0.54, 0.46].enumerated() {
      XCTAssertNil(
        controller.ingestSample(
          fraction: frac,
          visibleHeight: winH * frac,
          committedStage: .peek,
          isGestureActive: true,
          currentRows: activeRows,
          now: downStart + .milliseconds(idx * 20)
        ),
        "Downward drag must keep 2 rows while dragging"
      )
    }
    let peekLanding = downStart + .milliseconds(120)
    // Spring arrives from 402.04pt to 393.3pt (still > 25pt/s on arrival frame) -> rejected
    XCTAssertNil(
      controller.ingestSample(
        fraction: 0.45,
        visibleHeight: 393.3,
        committedStage: .peek,
        isGestureActive: false,
        currentRows: activeRows,
        now: peekLanding
      )
    )
    // First low-velocity frame at 393.3pt starts the 80ms stillness anchor
    let peekAnchor = peekLanding + .milliseconds(16)
    XCTAssertNil(
      controller.ingestSample(
        fraction: 0.45,
        visibleHeight: 393.3,
        committedStage: .peek,
        isGestureActive: false,
        currentRows: activeRows,
        now: peekAnchor
      )
    )
    XCTAssertNil(
      controller.ingestSample(
        fraction: 0.45,
        visibleHeight: 393.3,
        committedStage: .peek,
        isGestureActive: false,
        currentRows: activeRows,
        now: peekAnchor + .milliseconds(48)
      )
    )
    let settledToOne = controller.ingestSample(
      fraction: 0.45,
      visibleHeight: 393.5,
      committedStage: .peek,
      isGestureActive: false,
      currentRows: activeRows,
      now: peekAnchor + .milliseconds(82)
    )
    XCTAssertEqual(settledToOne, 1)
  }

  func testM514DrawerAxisParameterizationTrailingGeometryCornersBackdropAndDismissThresholds() {
    // 1. Axis resolution across portrait, iPad regular landscape, iPhone compact-height landscape, and narrow iPad Split View
    let regularLandscapeTraits = UITraitCollection(traitsFrom: [
      UITraitCollection(horizontalSizeClass: .regular),
      UITraitCollection(verticalSizeClass: .regular),
    ])
    let iPhoneLandscapeTraits = UITraitCollection(traitsFrom: [
      UITraitCollection(horizontalSizeClass: .compact),
      UITraitCollection(verticalSizeClass: .compact),
    ])
    let compactSplitViewTraits = UITraitCollection(traitsFrom: [
      UITraitCollection(horizontalSizeClass: .compact),
      UITraitCollection(verticalSizeClass: .regular),
    ])

    XCTAssertEqual(
      DrawerAxis.resolve(containerSize: CGSize(width: 402, height: 874), traitCollection: compactSplitViewTraits),
      .bottom
    )
    XCTAssertEqual(
      DrawerAxis.resolve(containerSize: CGSize(width: 1194, height: 834), traitCollection: regularLandscapeTraits),
      .trailing
    )
    XCTAssertEqual(
      DrawerAxis.resolve(containerSize: CGSize(width: 874, height: 402), traitCollection: iPhoneLandscapeTraits),
      .trailing
    )
    XCTAssertEqual(
      DrawerAxis.resolve(containerSize: CGSize(width: 500, height: 420), traitCollection: compactSplitViewTraits),
      .bottom,
      "Compact-width regular-height iPad Split View window must stay on .bottom axis"
    )

    // 2. Axis-derived detents, corner masks, translations, search slide directions, and trailing panel width
    XCTAssertTrue(DrawerAxis.bottom.supportsPeekDetent)
    XCTAssertFalse(DrawerAxis.trailing.supportsPeekDetent)

    XCTAssertEqual(DrawerAxis.bottom.maskedCorners, [.layerMinXMinYCorner, .layerMaxXMinYCorner])
    XCTAssertEqual(DrawerAxis.trailing.maskedCorners, [.layerMinXMinYCorner, .layerMinXMaxYCorner])

    // Full-bleed trailing drawer geometry: right rail sits inside the pure-black trailing zone (46pt buttons, 16pt gap, 16pt margins = 78pt strip)
    XCTAssertEqual(DrawerAxis.trailingRailButtonDiameter, 46, accuracy: 0.001)
    XCTAssertEqual(DrawerAxis.trailingRailButtonSpacing, 16, accuracy: 0.001)
    XCTAssertEqual(DrawerAxis.trailingPanelToRailGap, 16, accuracy: 0.001)
    XCTAssertEqual(DrawerAxis.trailingRailScreenMargin, 16, accuracy: 0.001)
    XCTAssertEqual(DrawerAxis.trailingRailStripWidth, 78, accuracy: 0.001)

    // iPhone landscape (874x402): ~13.1% left peek (115pt) + seamless full-height full-trailing drawer (759pt, maxX == 874)
    XCTAssertEqual(DrawerAxis.trailingLeftPeekWidth(screenWidth: 874), 115, accuracy: 0.001)
    XCTAssertEqual(DrawerAxis.trailingPanelWidth(screenWidth: 874), 759, accuracy: 0.001)
    let resting874 = DrawerAxis.trailing.restingAssemblyFrame(in: CGRect(x: 0, y: 0, width: 874, height: 402))
    XCTAssertEqual(resting874.minX, 115, accuracy: 0.001)
    XCTAssertEqual(resting874.width, 759, accuracy: 0.001)
    XCTAssertEqual(resting874.maxX, 874, accuracy: 0.001)
    XCTAssertEqual(resting874.minY, 0, accuracy: 0.001)
    XCTAssertEqual(resting874.height, 402, accuracy: 0.001)

    // iPad Pro 11" landscape (1210x834): thin left peek (38pt) + seamless full-height full-trailing drawer (1172pt, maxX == 1210)
    XCTAssertEqual(DrawerAxis.trailingLeftPeekWidth(screenWidth: 1210), 38, accuracy: 0.001)
    XCTAssertEqual(DrawerAxis.trailingPanelWidth(screenWidth: 1210), 1172, accuracy: 0.001)
    let resting1210 = DrawerAxis.trailing.restingAssemblyFrame(in: CGRect(x: 0, y: 0, width: 1210, height: 834))
    XCTAssertEqual(resting1210.minX, 38, accuracy: 0.001)
    XCTAssertEqual(resting1210.width, 1172, accuracy: 0.001)
    XCTAssertEqual(resting1210.maxX, 1210, accuracy: 0.001)
    XCTAssertEqual(resting1210.minY, 0, accuracy: 0.001)
    XCTAssertEqual(resting1210.height, 834, accuracy: 0.001)

    // Slide translation vector parameterized by axis
    XCTAssertEqual(DrawerAxis.bottom.translation(forOpenProgress: 0.25, travelDistance: 400), CGPoint(x: 0, y: 300))
    XCTAssertEqual(DrawerAxis.trailing.translation(forOpenProgress: 0.25, travelDistance: 800), CGPoint(x: 600, y: 0))

    // Search slide direction parameterized by axis (bottom from +Y, trailing from +X)
    XCTAssertEqual(DrawerAxis.bottom.searchSlideOffset(revealProgress: 0, travelDistance: 80), CGSize(width: 0, height: 80))
    XCTAssertEqual(DrawerAxis.trailing.searchSlideOffset(revealProgress: 0, travelDistance: 80), CGSize(width: 80, height: 0))

    // 3. Trailing backdrop metrics: scale 1 -> 0.94, translateX 0 -> -8pt, dimOpacity 0 -> 0.18
    let closedBackdrop = DrawerAxis.trailing.backdropTransformMetrics(progress: 0)
    XCTAssertEqual(closedBackdrop.scale, 1.0, accuracy: 0.0001)
    XCTAssertEqual(closedBackdrop.translateX, 0, accuracy: 0.0001)
    XCTAssertEqual(closedBackdrop.dimOpacity, 0, accuracy: 0.0001)

    let openBackdrop = DrawerAxis.trailing.backdropTransformMetrics(progress: 1.0)
    XCTAssertEqual(openBackdrop.scale, 0.94, accuracy: 0.0001)
    XCTAssertEqual(openBackdrop.translateX, -8.0, accuracy: 0.0001)
    XCTAssertEqual(openBackdrop.dimOpacity, 0.18, accuracy: 0.0001)
    XCTAssertFalse(openBackdrop.topPinnedVerticalScale)

    // 4. Unified dismiss thresholds (> 30% progress OR > 800 pt/s along dismiss axis)
    XCTAssertFalse(DrawerAxis.shouldDismissOnDragEnd(dismissFraction: 0.29, velocityAlongDismissAxis: 240))
    XCTAssertTrue(DrawerAxis.shouldDismissOnDragEnd(dismissFraction: 0.31, velocityAlongDismissAxis: 0))
    XCTAssertFalse(DrawerAxis.shouldDismissOnDragEnd(dismissFraction: 0.12, velocityAlongDismissAxis: 790))
    XCTAssertTrue(DrawerAxis.shouldDismissOnDragEnd(dismissFraction: 0.12, velocityAlongDismissAxis: 820))
    XCTAssertFalse(DrawerAxis.shouldDismissOnDragEnd(dismissFraction: 0.22, velocityAlongDismissAxis: -600))
  }

  @MainActor
  func testFullScreenEntryGeometryPolicyFramelessCardsAndSkeletonCrossFade() {
    let fullScreenPortrait = LauncherPresentationGeometryPolicy.resolve(
      mode: .fullScreenEntry,
      axis: .bottom,
      screenWidth: 402
    )
    XCTAssertTrue(fullScreenPortrait.isPureBlackFullBleed)
    XCTAssertEqual(fullScreenPortrait.containerCornerRadius, 0, accuracy: 0.001)
    XCTAssertFalse(fullScreenPortrait.showsContainerBorder)
    XCTAssertFalse(fullScreenPortrait.supportsPeekDetent)
    XCTAssertFalse(fullScreenPortrait.showsGrabber)
    XCTAssertEqual(fullScreenPortrait.trailingLeftPeekWidth, 0, accuracy: 0.001)

    let fullScreenLandscape = LauncherPresentationGeometryPolicy.resolve(
      mode: .fullScreenEntry,
      axis: .trailing,
      screenWidth: 874,
      trailingCutoutInset: 62
    )
    XCTAssertTrue(fullScreenLandscape.isPureBlackFullBleed)
    XCTAssertEqual(fullScreenLandscape.containerCornerRadius, 0, accuracy: 0.001)
    XCTAssertFalse(fullScreenLandscape.showsContainerBorder)
    XCTAssertFalse(fullScreenLandscape.supportsPeekDetent)
    XCTAssertFalse(fullScreenLandscape.showsGrabber)
    XCTAssertEqual(fullScreenLandscape.trailingLeftPeekWidth, 0, accuracy: 0.001)

    let drawerPortrait = LauncherPresentationGeometryPolicy.resolve(
      mode: .sessionDrawer,
      axis: .bottom,
      screenWidth: 402
    )
    XCTAssertFalse(drawerPortrait.isPureBlackFullBleed)
    XCTAssertEqual(drawerPortrait.containerCornerRadius, AppLibrarySheetView.cardCornerRadius, accuracy: 0.001)
    XCTAssertTrue(drawerPortrait.showsContainerBorder)
    XCTAssertTrue(drawerPortrait.supportsPeekDetent)
    XCTAssertTrue(drawerPortrait.showsGrabber)

    let drawerLandscape = LauncherPresentationGeometryPolicy.resolve(
      mode: .sessionDrawer,
      axis: .trailing,
      screenWidth: 874
    )
    XCTAssertFalse(drawerLandscape.isPureBlackFullBleed)
    XCTAssertEqual(drawerLandscape.containerCornerRadius, 24, accuracy: 0.001)
    XCTAssertFalse(drawerLandscape.showsContainerBorder)
    XCTAssertFalse(drawerLandscape.supportsPeekDetent)
    XCTAssertFalse(drawerLandscape.showsGrabber)
    XCTAssertGreaterThan(drawerLandscape.trailingLeftPeekWidth, 0)

    // NearBlackDrawerGlassUIView pure-black edge-to-edge configuration for .fullScreenEntry
    let glass = NearBlackDrawerGlassUIView(axis: .bottom, cornerRadius: 28)
    glass.applyPresentationConfiguration(axis: .bottom, cornerRadius: 0, isFullScreenPureBlack: true)
    XCTAssertTrue(glass.blurView.isHidden)
    XCTAssertEqual(glass.darkTintOverlay.backgroundColor, UIColor.black)
    XCTAssertEqual(glass.layer.cornerRadius, 0, accuracy: 0.001)
    XCTAssertEqual(glass.layer.maskedCorners, [])

    glass.applyPresentationConfiguration(axis: .bottom, cornerRadius: 28, isFullScreenPureBlack: false)
    XCTAssertFalse(glass.blurView.isHidden)
    XCTAssertEqual(glass.layer.cornerRadius, 28, accuracy: 0.001)
    XCTAssertEqual(glass.layer.maskedCorners, [.layerMinXMinYCorner, .layerMaxXMinYCorner])

    // Frameless flat window grouping + 0.30s skeleton cross-fade
    XCTAssertEqual(DrawerWindowReflowPlanner.cardPadding, 0, accuracy: 0.001)
    XCTAssertEqual(DrawerWindowReflowPlanner.headerToTilesSpacing, 6, accuracy: 0.001)
    XCTAssertEqual(DrawerSkeletonVisualSpec.crossFadeDuration, 0.30, accuracy: 0.001)
  }

  @MainActor
  func testPortraitAndLandscapeSkeletonViewsStayStrictlyWithinContainerWidth() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilSkeletonBounds-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.test.skelbounds.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let session = PinnaceSessionClient(identity: identity, trustedStore: store)
    session.setStateForTesting(.streaming, activeHostKey: "host-skel-bounds")

    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let win = UIWindow(windowScene: scene)
    defer {
      win.rootViewController = nil
      win.isHidden = true
    }

    // 1. Portrait standard iPhone width (393 x 852) in .fullScreenEntry mode:
    // Window skeleton rows (~487pt wide) MUST clip inside 393pt and NEVER widen All Apps (4 cols) or bottom search + `•••`.
    let portraitWidth: CGFloat = 393
    let portraitHeight: CGFloat = 852
    win.frame = CGRect(x: 0, y: 0, width: portraitWidth, height: portraitHeight)

    let portraitVC = UIHostingController(
      rootView: AppLibrarySheetView(
        session: session,
        isPresented: .constant(true),
        selectedDetent: .constant(.large),
        containerSize: CGSize(width: portraitWidth, height: portraitHeight),
        settings: AppSettings(),
        presentationMode: .fullScreenEntry
      )
    )
    win.rootViewController = portraitVC
    win.isHidden = false
    portraitVC.view.frame = win.bounds
    win.layoutIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.08))
    win.layoutIfNeeded()

    func allDescendants(of root: UIView) -> [UIView] {
      var list: [UIView] = [root]
      for sub in root.subviews {
        list.append(contentsOf: allDescendants(of: sub))
      }
      return list
    }

    func accessibilityFramesByID(in root: UIView) -> [String: CGRect] {
      var result: [String: CGRect] = [:]
      var visited = Set<ObjectIdentifier>()

      func visit(_ element: Any) {
        let objID = ObjectIdentifier(element as AnyObject)
        guard visited.insert(objID).inserted else { return }
        if let identification = element as? UIAccessibilityIdentification,
           let identifier = identification.accessibilityIdentifier,
           !identifier.isEmpty {
          if let view = element as? UIView {
            result[identifier] = view.convert(view.bounds, to: win)
          } else if let acc = element as? NSObject {
            result[identifier] = acc.accessibilityFrame
          }
        }
        if let view = element as? UIView {
          let count = view.accessibilityElementCount()
          if count != NSNotFound && count > 0 {
            for idx in 0..<count {
              if let child = view.accessibilityElement(at: idx) {
                visit(child)
              }
            }
          }
          for sub in view.subviews {
            visit(sub)
          }
        } else if let obj = element as? NSObject {
          let count = obj.accessibilityElementCount()
          if count != NSNotFound && count > 0 {
            for idx in 0..<count {
              if let child = obj.accessibilityElement(at: idx) {
                visit(child)
              }
            }
          }
        }
      }

      visit(root)
      return result
    }

    let portraitViews = allDescendants(of: portraitVC.view)
    let portraitScrollViews = portraitViews.compactMap { $0 as? UIScrollView }
    XCTAssertGreaterThanOrEqual(portraitScrollViews.count, 2, "Expected vertical outer and horizontal window ScrollViews in portrait skeleton")
    for sv in portraitScrollViews {
      let frameInWin = sv.convert(sv.bounds, to: win)
      XCTAssertLessThanOrEqual(
        frameInWin.width,
        portraitWidth + 0.5,
        "Portrait skeleton ScrollView width (\(frameInWin.width)) must not exceed 393pt"
      )
      XCTAssertLessThanOrEqual(
        frameInWin.maxX,
        portraitWidth + 0.5,
        "Portrait skeleton ScrollView maxX (\(frameInWin.maxX)) must stay inside 393pt"
      )
    }

    // Outer vertical ScrollView contentSize must NOT expand horizontally beyond 393pt
    let verticalSkeletonScroll = try XCTUnwrap(
      portraitScrollViews.first(where: { $0.convert($0.bounds, to: win).height > 400 }),
      "Expected vertical skeleton ScrollView"
    )
    XCTAssertLessThanOrEqual(
      verticalSkeletonScroll.contentSize.width,
      portraitWidth + 0.5,
      "Vertical skeleton ScrollView contentSize.width (\(verticalSkeletonScroll.contentSize.width)) must not stretch past 393pt"
    )

    // Bottom search UITextField must fit strictly left of the 44pt `•••` button (393 - 16 - 44 - 10 = 323pt)
    let searchTextField = try XCTUnwrap(
      portraitViews.compactMap { $0 as? UITextField }.first(where: { $0.placeholder == "搜索应用和窗口" }),
      "Bottom search UITextField must remain mounted during skeleton phase"
    )
    let searchFieldFrame = searchTextField.convert(searchTextField.bounds, to: win)
    XCTAssertGreaterThanOrEqual(searchFieldFrame.minX, 16)
    XCTAssertLessThanOrEqual(
      searchFieldFrame.maxX,
      portraitWidth - 16 - 44 - 10 + 1.0,
      "Search UITextField maxX (\(searchFieldFrame.maxX)) overflowed and would push `•••` button off-screen"
    )

    // All 8 All Apps skeleton icon bones (4 columns x 2 rows) must lie strictly inside [16, 377]
    let boneFramesInWindow: [CGRect] = portraitViews
      .compactMap { $0 as? SkeletonBoneUIView }
      .map { $0.convert($0.bounds, to: win) }
    let allAppsIconBones = boneFramesInWindow.filter {
      abs($0.width - AppLibraryLayoutSpec.portraitAllAppsIconSize) < 1.0
        && abs($0.height - AppLibraryLayoutSpec.portraitAllAppsIconSize) < 1.0
    }
    XCTAssertEqual(allAppsIconBones.count, 8, "Expected 4x2 = 8 All Apps icon skeleton bones")
    for (idx, frame) in allAppsIconBones.enumerated() {
      XCTAssertGreaterThanOrEqual(
        frame.minX,
        16 - 0.5,
        "All Apps skeleton icon \(idx) minX (\(frame.minX)) clipped on left"
      )
      XCTAssertLessThanOrEqual(
        frame.maxX,
        portraitWidth - 16 + 0.5,
        "All Apps skeleton icon \(idx) maxX (\(frame.maxX)) overflowed 393 - 16 = 377pt"
      )
    }

    // All 6 Dock skeleton bones must also lie strictly inside [16, 377]
    let expectedDockSize = AppLibraryLayoutSpec.portraitDockIconSize(containerWidth: portraitWidth - 32)
    let dockBones = boneFramesInWindow.filter {
      abs($0.width - expectedDockSize) < 1.0 && abs($0.height - expectedDockSize) < 1.0
    }
    XCTAssertEqual(dockBones.count, 6, "Expected 6 Dock skeleton bones")
    for (idx, frame) in dockBones.enumerated() {
      XCTAssertGreaterThanOrEqual(frame.minX, 16 - 0.5)
      XCTAssertLessThanOrEqual(frame.maxX, portraitWidth - 16 + 0.5, "Dock bone \(idx) maxX overflowed")
    }

    // Verify `libraryMoreButton` accessibility frame is strictly within [300, 377]
    let portraitAccFrames = accessibilityFramesByID(in: portraitVC.view)
    if let moreFrame = portraitAccFrames["libraryMoreButton"] {
      XCTAssertGreaterThanOrEqual(moreFrame.width, 40)
      XCTAssertLessThanOrEqual(moreFrame.maxX, portraitWidth - 16 + 1.0)
    }

    // 2. Landscape standard iPhone width (874 x 402) in .fullScreenEntry mode:
    // 3-column skeleton must stay strictly inside the panel width left of the right rail.
    let landscapeSize = CGSize(width: 874, height: 402)
    win.frame = CGRect(origin: .zero, size: landscapeSize)
    let landscapeVC = UIHostingController(
      rootView: AppLibrarySheetView(
        session: session,
        isPresented: .constant(true),
        selectedDetent: .constant(.large),
        containerSize: landscapeSize,
        settings: AppSettings(),
        presentationMode: .fullScreenEntry
      )
    )
    win.rootViewController = landscapeVC
    landscapeVC.view.frame = win.bounds
    win.layoutIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.08))
    win.layoutIfNeeded()

    let landscapeViews = allDescendants(of: landscapeVC.view)
    let landscapeBones = landscapeViews
      .compactMap { $0 as? SkeletonBoneUIView }
      .map { $0.convert($0.bounds, to: win) }
    XCTAssertFalse(landscapeBones.isEmpty, "Expected landscape skeleton bones to be mounted")
    let maxAllowedLandscapeX = landscapeSize.width - DrawerAxis.trailingRailStripWidth + 1.0
    for (idx, frame) in landscapeBones.enumerated() {
      XCTAssertLessThanOrEqual(
        frame.maxX,
        maxAllowedLandscapeX,
        "Landscape skeleton bone \(idx) maxX (\(frame.maxX)) overflowed into right button rail (\(maxAllowedLandscapeX))"
      )
    }
  }

  @MainActor
  func testProgrammaticDrawerDismissRestoresTrailingHUDAlpha() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let win = UIWindow(windowScene: scene)
    defer {
      win.rootViewController = nil
      win.isHidden = true
    }

    let landscapeSize = CGSize(width: 874, height: 402)
    win.frame = CGRect(origin: .zero, size: landscapeSize)

    let controller = DrawerPresentationController()
    win.rootViewController = controller
    win.isHidden = false
    controller.view.frame = win.bounds
    win.layoutIfNeeded()

    var hudAlphaEvents: [(CGFloat, Bool)] = []
    controller.onTrailingInteractiveHUDAlphaChanged = { alpha, animated in
      hudAlphaEvents.append((alpha, animated))
    }

    controller.syncPresentation(
      isPresented: true,
      requestedStage: .large,
      presentationMode: .sessionDrawer
    )
    XCTAssertTrue(controller.debugIsAppliedPresented)

    hudAlphaEvents.removeAll()
    controller.syncPresentation(
      isPresented: false,
      requestedStage: .collapsed,
      presentationMode: .sessionDrawer
    )
    XCTAssertFalse(controller.debugIsAppliedPresented)
    XCTAssertEqual(hudAlphaEvents.last?.0, 1.0)
    XCTAssertEqual(hudAlphaEvents.last?.1, true)
  }
}

