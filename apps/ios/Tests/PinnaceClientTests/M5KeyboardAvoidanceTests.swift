import PinnaceProtocol
import SwiftUI
import UIKit
import XCTest
@testable import PinnaceClient

final class M5KeyboardAvoidanceTests: XCTestCase {
  // MARK: - 1. Floating Bottom Bar Visibility & HUD Window Teardown/Restore

  @MainActor
  func testSessionBottomBarHidesWhenKeyboardVisibleAndRestoresOnHide() throws {
    // Keyboard hidden -> bottom bar visible
    XCTAssertTrue(
      SessionBottomBarLayout.isSessionBottomBarVisible(
        isStreaming: true,
        isPresentationSettled: true,
        isScreenLocked: false,
        hasModalSheet: false,
        isLibraryDrawerPresented: false,
        isKeyboardVisible: false
      )
    )

    // Keyboard visible -> bottom bar MUST hide
    XCTAssertFalse(
      SessionBottomBarLayout.isSessionBottomBarVisible(
        isStreaming: true,
        isPresentationSettled: true,
        isScreenLocked: false,
        hasModalSheet: false,
        isLibraryDrawerPresented: false,
        isKeyboardVisible: true
      )
    )

    // PassthroughHUDWindow lifecycle: tears down on keyboard show, restores on keyboard hide
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let hudController = SessionHUDOverlayWindowController()
    defer { hudController.teardown() }

    let rects = SessionBottomBarLayout.fallbackInteractiveRects(
      screenSize: CGSize(width: 402, height: 874),
      safeAreaBottom: 34,
      showsTouchBar: false
    )

    hudController.update(
      in: scene,
      isVisible: SessionBottomBarLayout.isSessionBottomBarVisible(
        isStreaming: true,
        isPresentationSettled: true,
        isScreenLocked: false,
        hasModalSheet: false,
        isLibraryDrawerPresented: false,
        isKeyboardVisible: false
      ),
      hasActivePopover: false,
      interactiveRects: rects
    ) {
      Color.clear
    }
    XCTAssertNotNil(hudController.window)
    XCTAssertEqual(hudController.window?.isHidden, false)

    // Keyboard appears -> HUD overlay window torn down immediately
    hudController.update(
      in: scene,
      isVisible: SessionBottomBarLayout.isSessionBottomBarVisible(
        isStreaming: true,
        isPresentationSettled: true,
        isScreenLocked: false,
        hasModalSheet: false,
        isLibraryDrawerPresented: false,
        isKeyboardVisible: true
      ),
      hasActivePopover: false,
      interactiveRects: []
    ) {
      Color.clear
    }
    XCTAssertNil(hudController.window)

    // Keyboard dismisses -> HUD overlay window restores immediately
    hudController.update(
      in: scene,
      isVisible: SessionBottomBarLayout.isSessionBottomBarVisible(
        isStreaming: true,
        isPresentationSettled: true,
        isScreenLocked: false,
        hasModalSheet: false,
        isLibraryDrawerPresented: false,
        isKeyboardVisible: false
      ),
      hasActivePopover: false,
      interactiveRects: rects
    ) {
      Color.clear
    }
    XCTAssertNotNil(hudController.window)
    XCTAssertEqual(hudController.window?.isHidden, false)
  }

  // MARK: - 2. Keyboard Avoidance Offset Calculation (Top Unoccluded / Bottom Lift / Clamp / Reset)

  func testKeyboardAvoidanceTopSearchStaysStillAndBottomInputLiftsWithBreathingMargin() {
    // iPhone 17 Portrait: 402x874, video container [0, 62, 402, 723] -> maxY = 785
    let containerFrame = CGRect(x: 0, y: 62, width: 402, height: 723)
    let hostSize = DisplaySize(width: 1206, height: 2168)
    let videoDims = CGSize(width: 1206, height: 2168)
    let keyboardTopY: CGFloat = 528 // includes 46pt InputAccessoryBar
    let keyboardOverlap: CGFloat = 874 - keyboardTopY // 346pt
    let breathing: CGFloat = 18
    let expectedVisibleBottomY = keyboardTopY - breathing // 510pt

    // Case A: Top search box (normalized y: 0.04..0.09, zero-width caret at 0.05..0.08) -> unoccluded -> offsetY == 0
    let topSearchState = TextInputState(
      frame: CGRect(x: 0.10, y: 0.04, width: 0.80, height: 0.05),
      caret: CGRect(x: 0.25, y: 0.05, width: 0.0, height: 0.03)
    )
    let topResult = KeyboardViewportAvoidanceCalculator.compute(
      isKeyboardVisible: true,
      keyboardTopY: keyboardTopY,
      keyboardOverlapHeight: keyboardOverlap,
      textInputState: topSearchState,
      recentTap: nil,
      now: 10.0,
      videoContainerFrame: containerFrame,
      hostDisplaySize: hostSize,
      videoDimensions: videoDims,
      scaleMode: .aspectFill,
      breathingMargin: breathing
    )
    XCTAssertEqual(topResult.offsetY, 0, accuracy: 0.01)
    XCTAssertEqual(topResult.visibleBottomY, expectedVisibleBottomY, accuracy: 0.01)
    XCTAssertEqual(topResult.focusSource, .caret(normalizedRect: topSearchState.caret!))

    // Case B: Bottom QQ input box (zero-width caret at y: 0.88..0.92) -> lifted cleanly so caret bottom == 510pt
    let bottomInputState = TextInputState(
      frame: CGRect(x: 0.05, y: 0.84, width: 0.90, height: 0.11),
      caret: CGRect(x: 0.22, y: 0.88, width: 0.0, height: 0.04)
    )
    let bottomResult = KeyboardViewportAvoidanceCalculator.compute(
      isKeyboardVisible: true,
      keyboardTopY: keyboardTopY,
      keyboardOverlapHeight: keyboardOverlap,
      textInputState: bottomInputState,
      recentTap: nil,
      now: 10.0,
      videoContainerFrame: containerFrame,
      hostDisplaySize: hostSize,
      videoDimensions: videoDims,
      scaleMode: .aspectFill,
      breathingMargin: breathing
    )
    let expectedFocusBottomY = containerFrame.minY + 0.92 * containerFrame.height // 62 + 665.16 = 727.16
    let expectedOffsetY = -(expectedFocusBottomY - expectedVisibleBottomY) // -217.16
    XCTAssertEqual(try XCTUnwrap(bottomResult.focusBottomY), expectedFocusBottomY, accuracy: 0.5)
    XCTAssertEqual(bottomResult.offsetY, expectedOffsetY, accuracy: 0.5)
    XCTAssertEqual((bottomResult.focusBottomY ?? 0) + bottomResult.offsetY, expectedVisibleBottomY, accuracy: 0.5)

    // Case C: Extreme bottom overshoot (caret.maxY == 1.04) clamps to -maxAllowedLift (never exceeds keyboardOverlap or bottom-of-video lift)
    let overshootState = TextInputState(
      frame: CGRect(x: 0.05, y: 0.95, width: 0.90, height: 0.09),
      caret: CGRect(x: 0.20, y: 0.99, width: 0.0, height: 0.05)
    )
    let clampedResult = KeyboardViewportAvoidanceCalculator.compute(
      isKeyboardVisible: true,
      keyboardTopY: keyboardTopY,
      keyboardOverlapHeight: keyboardOverlap,
      textInputState: overshootState,
      recentTap: nil,
      now: 10.0,
      videoContainerFrame: containerFrame,
      hostDisplaySize: hostSize,
      videoDimensions: videoDims,
      scaleMode: .aspectFill,
      breathingMargin: breathing
    )
    let maxLiftToRevealVideoBottom = containerFrame.maxY - expectedVisibleBottomY // 785 - 510 = 275
    XCTAssertEqual(clampedResult.maxAllowedLift, maxLiftToRevealVideoBottom, accuracy: 0.5)
    XCTAssertEqual(clampedResult.offsetY, -maxLiftToRevealVideoBottom, accuracy: 0.5)
    XCTAssertLessThanOrEqual(abs(clampedResult.offsetY), keyboardOverlap)

    // Case D: Keyboard hidden -> offsetY resets strictly to 0
    let hiddenResult = KeyboardViewportAvoidanceCalculator.compute(
      isKeyboardVisible: false,
      keyboardTopY: 874,
      keyboardOverlapHeight: 0,
      textInputState: bottomInputState,
      recentTap: nil,
      now: 11.0,
      videoContainerFrame: containerFrame,
      hostDisplaySize: hostSize,
      videoDimensions: videoDims,
      scaleMode: .aspectFill,
      breathingMargin: breathing
    )
    XCTAssertEqual(hiddenResult.offsetY, 0, accuracy: 0.001)
    XCTAssertEqual(hiddenResult.maxAllowedLift, 0, accuracy: 0.001)
  }

  // MARK: - 3. Three-Tier Priority, TextInputMoved Line-Wrap Following, Recent Tap Fallback & Manual Pan

  func testThreeTierFocusPriorityRecentTapFallbackLineWrapAndManualPan() {
    let containerFrame = CGRect(x: 0, y: 62, width: 402, height: 723)
    let hostSize = DisplaySize(width: 1206, height: 2168)
    let videoDims = CGSize(width: 1206, height: 2168)
    let keyboardTopY: CGFloat = 528
    let keyboardOverlap: CGFloat = 346

    var coordinator = KeyboardAvoidanceCoordinator()

    // 1. Tier-3 fallback (Electron / QQ with no Accessibility textInputState): recent tap within 5s lifts smoothly
    coordinator.recordCanvasTap(normalizedPoint: CGPoint(x: 0.45, y: 0.90), timestamp: 100.0)
    let tapResult = coordinator.updateKeyboardFrame(
      isVisible: true,
      keyboardTopY: keyboardTopY,
      keyboardOverlapHeight: keyboardOverlap,
      textInputState: nil,
      videoContainerFrame: containerFrame,
      hostDisplaySize: hostSize,
      videoDimensions: videoDims,
      scaleMode: .aspectFill,
      now: 102.0 // 2s <= 5s
    )
    XCTAssertEqual(tapResult.focusSource, .recentTap(normalizedPoint: CGPoint(x: 0.45, y: 0.90)))
    XCTAssertLessThan(coordinator.currentOffsetY, -180, "Bottom tap fallback must lift viewport above keyboard")

    // Latched tap survives keyboard accessory bar height jitter even > 5s later while keyboard stays continuously open
    let jitterResult = coordinator.updateKeyboardFrame(
      isVisible: true,
      keyboardTopY: 520,
      keyboardOverlapHeight: 354,
      textInputState: nil,
      videoContainerFrame: containerFrame,
      hostDisplaySize: hostSize,
      videoDimensions: videoDims,
      scaleMode: .aspectFill,
      now: 112.0 // 12s after tap, still latched while keyboard stayed open
    )
    XCTAssertEqual(jitterResult.focusSource, .recentTap(normalizedPoint: CGPoint(x: 0.45, y: 0.90)))
    XCTAssertLessThan(coordinator.currentOffsetY, -190)

    // Hide keyboard -> resets offset & clears latch; stale tap (> 5s old) will NOT trigger Tier-3 on next open
    _ = coordinator.updateKeyboardFrame(
      isVisible: false,
      keyboardTopY: 874,
      keyboardOverlapHeight: 0,
      textInputState: nil,
      videoContainerFrame: containerFrame,
      hostDisplaySize: hostSize,
      videoDimensions: videoDims,
      scaleMode: .aspectFill,
      now: 113.0
    )
    XCTAssertEqual(coordinator.currentOffsetY, 0, accuracy: 0.001)
    XCTAssertNil(coordinator.latchedTapPoint)

    let staleTapResult = coordinator.updateKeyboardFrame(
      isVisible: true,
      keyboardTopY: keyboardTopY,
      keyboardOverlapHeight: keyboardOverlap,
      textInputState: nil,
      videoContainerFrame: containerFrame,
      hostDisplaySize: hostSize,
      videoDimensions: videoDims,
      scaleMode: .aspectFill,
      now: 120.0 // 20s since tap -> expired
    )
    XCTAssertEqual(staleTapResult.focusSource, .none)
    XCTAssertEqual(coordinator.currentOffsetY, 0, accuracy: 0.001)

    // 2. Tier-2 fallback (valid frame, nil caret) lifts to show bottom of chat input box
    let frameOnlyState = TextInputState(
      frame: CGRect(x: 0.05, y: 0.80, width: 0.90, height: 0.14),
      caret: nil
    )
    XCTAssertTrue(
      coordinator.updateTextInputState(
        frameOnlyState,
        eventKind: .focus,
        videoContainerFrame: containerFrame,
        hostDisplaySize: hostSize,
        videoDimensions: videoDims,
        scaleMode: .aspectFill,
        now: 120.5
      )
    )
    XCTAssertEqual(coordinator.lastFocusSource, .frame(normalizedRect: frameOnlyState.frame))
    let expectedFrameBottomY = containerFrame.minY + 0.94 * containerFrame.height
    XCTAssertEqual(coordinator.currentOffsetY, -(expectedFrameBottomY - 510), accuracy: 0.5)

    // 3. Tier-1 caret & textInputMoved multi-line wrap following
    let line1State = TextInputState(
      frame: CGRect(x: 0.05, y: 0.78, width: 0.90, height: 0.18),
      caret: CGRect(x: 0.20, y: 0.82, width: 0, height: 0.035) // maxY = 0.855
    )
    _ = coordinator.updateTextInputState(
      line1State,
      eventKind: .moved,
      videoContainerFrame: containerFrame,
      hostDisplaySize: hostSize,
      videoDimensions: videoDims,
      scaleMode: .aspectFill,
      now: 121.0
    )
    let offsetLine1 = coordinator.currentOffsetY
    XCTAssertEqual(coordinator.lastFocusSource, .caret(normalizedRect: line1State.caret!))

    let line2State = TextInputState(
      frame: CGRect(x: 0.05, y: 0.78, width: 0.90, height: 0.18),
      caret: CGRect(x: 0.15, y: 0.88, width: 0, height: 0.035) // maxY = 0.915 (wrapped lower)
    )
    XCTAssertTrue(
      coordinator.updateTextInputState(
        line2State,
        eventKind: .moved,
        videoContainerFrame: containerFrame,
        hostDisplaySize: hostSize,
        videoDimensions: videoDims,
        scaleMode: .aspectFill,
        now: 121.5
      )
    )
    let offsetLine2 = coordinator.currentOffsetY
    XCTAssertLessThan(offsetLine2, offsetLine1 - 30, "Wrapping to next line must smoothly lift viewport further up")

    // 4. User manually drags downward to read chat history -> stays where user dragged, no forced snap-back
    let panDown = coordinator.applyManualPanDelta(+100)
    XCTAssertEqual(panDown.consumedY, 100, accuracy: 0.5)
    XCTAssertEqual(panDown.remainingY, 0, accuracy: 0.5)
    XCTAssertTrue(coordinator.isUserManuallyPanned)
    let offsetAfterManualPan = coordinator.currentOffsetY
    XCTAssertEqual(offsetAfterManualPan, offsetLine2 + 100, accuracy: 0.5)

    // Passive textInputMoved while browsing history must NOT snap viewport back
    let line3State = TextInputState(
      frame: CGRect(x: 0.05, y: 0.78, width: 0.90, height: 0.18),
      caret: CGRect(x: 0.15, y: 0.91, width: 0, height: 0.035)
    )
    XCTAssertFalse(
      coordinator.updateTextInputState(
        line3State,
        eventKind: .moved,
        videoContainerFrame: containerFrame,
        hostDisplaySize: hostSize,
        videoDimensions: videoDims,
        scaleMode: .aspectFill,
        now: 122.0
      )
    )
    XCTAssertEqual(coordinator.currentOffsetY, offsetAfterManualPan, accuracy: 0.5)

    // Dragging past top boundary (offset == 0) passes excess delta into remainingY for remote Mac scrolling
    let panPastTop = coordinator.applyManualPanDelta(+300)
    XCTAssertEqual(coordinator.currentOffsetY, 0, accuracy: 0.01)
    XCTAssertGreaterThan(panPastTop.remainingY, 100)

    // Resuming typing clears manual pan override and follows caret back to line 3
    coordinator.noteLocalTypingOrKeyInput()
    XCTAssertFalse(coordinator.isUserManuallyPanned)
    XCTAssertTrue(
      coordinator.updateTextInputState(
        line3State,
        eventKind: .moved,
        videoContainerFrame: containerFrame,
        hostDisplaySize: hostSize,
        videoDimensions: videoDims,
        scaleMode: .aspectFill,
        now: 123.0
      )
    )
    let expectedLine3BottomY = containerFrame.minY + 0.945 * containerFrame.height
    XCTAssertEqual(coordinator.currentOffsetY, -(expectedLine3BottomY - 510), accuracy: 0.5)
  }

  // MARK: - 4. Inverse Coordinate Mapping Accuracy (< 0.5pt) Under Lift + Zoom + Portrait/Landscape/iPad

  func testViewportInputCoordinateMapperPrecisionWithKeyboardLiftAndZoomAcrossFormFactors() {
    let cases: [(name: String, bounds: CGRect, host: DisplaySize, offsetY: CGFloat, zoom: CGFloat, zoomTx: CGPoint)] = [
      (
        "iPhone 17 Portrait Lift",
        CGRect(x: 0, y: 62, width: 402, height: 723),
        DisplaySize(width: 1206, height: 2168),
        -224.5,
        1.0,
        .zero
      ),
      (
        "iPhone 17 Portrait Lift + 1.6x Zoom",
        CGRect(x: 0, y: 62, width: 402, height: 723),
        DisplaySize(width: 1206, height: 2168),
        -190.0,
        1.6,
        CGPoint(x: -45, y: -60)
      ),
      (
        "iPhone 17 Landscape Dynamic Island Lift",
        CGRect(x: 64, y: 0, width: 746, height: 381),
        DisplaySize(width: 2238, height: 1142),
        -178.0,
        1.0,
        .zero
      ),
      (
        "iPad Portrait Lift",
        CGRect(x: 0, y: 24, width: 834, height: 1086),
        DisplaySize(width: 1668, height: 2172),
        -260.0,
        1.0,
        .zero
      ),
    ]

    let probes: [CGPoint] = [
      CGPoint(x: 0.25, y: 0.45), // chat history bubble
      CGPoint(x: 0.48, y: 0.89), // middle of bottom input line
      CGPoint(x: 0.92, y: 0.93), // send button near bottom-right
      CGPoint(x: 0.12, y: 0.72), // emoji / attachment button
    ]

    for c in cases {
      let mapper = ViewportInputCoordinateMapper(
        viewportBounds: c.bounds,
        hostDisplaySize: c.host,
        videoDimensions: CGSize(width: CGFloat(c.host.width), height: CGFloat(c.host.height)),
        scaleMode: .aspectFit,
        contentOffsetY: c.offsetY,
        contentZoomScale: c.zoom,
        contentZoomTranslation: c.zoomTx
      )
      for targetNorm in probes {
        let renderedPt = mapper.viewPoint(fromNormalized: targetNorm)
        let roundTripNorm = mapper.normalizedPoint(fromViewPoint: renderedPt)
        let errorXPt = abs(roundTripNorm.x - targetNorm.x) * c.bounds.width
        let errorYPt = abs(roundTripNorm.y - targetNorm.y) * c.bounds.height
        XCTAssertLessThan(errorXPt, 0.5, "\(c.name) X round-trip error exceeded 0.5pt for \(targetNorm)")
        XCTAssertLessThan(errorYPt, 0.5, "\(c.name) Y round-trip error exceeded 0.5pt for \(targetNorm)")

        let hostPx = mapper.hostPixelPoint(fromViewPoint: renderedPt)
        XCTAssertEqual(hostPx.x, targetNorm.x * CGFloat(c.host.width), accuracy: 0.5)
        XCTAssertEqual(hostPx.y, targetNorm.y * CGFloat(c.host.height), accuracy: 0.5)
      }
    }
  }

  @MainActor
  func testSessionCanvasViewControllerTouchAndTrackpadInverseMappingUnderKeyboardLift() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    let vc = SessionCanvasViewController()
    vc.videoScaleMode = .aspectFit
    vc.enforceLandscapeSideSafeArea = true
    vc.autoReserveBottomDockHeight = true
    window.rootViewController = vc
    window.isHidden = false
    defer { window.isHidden = true }

    let base = window.safeAreaInsets
    vc.additionalSafeAreaInsets = UIEdgeInsets(
      top: 62 - base.top,
      left: -base.left,
      bottom: 34 - base.bottom,
      right: -base.right
    )
    window.bounds = CGRect(x: 0, y: 0, width: 402, height: 874)
    vc.view.frame = window.bounds
    vc.view.setNeedsLayout()
    vc.view.layoutIfNeeded()

    let containerFrame = vc.videoContainerView.frame
    XCTAssertEqual(containerFrame.width, 402, accuracy: 0.5)

    // Focus bottom input caret (y: 0.88..0.92) & present keyboard (topY = 528, height = 346)
    let bottomInput = TextInputState(
      frame: CGRect(x: 0.04, y: 0.84, width: 0.92, height: 0.11),
      caret: CGRect(x: 0.28, y: 0.88, width: 0, height: 0.04)
    )
    vc.updateTextInputState(bottomInput, eventKind: .focus, sequence: 1, now: 10.0)
    vc.handleKeyboardFrameChangeForTesting(
      endFrameInView: CGRect(x: 0, y: 528, width: 402, height: 346),
      isHiding: false,
      duration: 0,
      now: 10.0
    )
    XCTAssertLessThan(vc.keyboardAvoidanceOffsetY, -150, "Canvas must lift video when bottom caret is covered by keyboard")

    // Verify visual rendered position from currentViewportCoordinateMapper matches actual UIKit videoView coordinate conversion
    let mapper = vc.currentViewportCoordinateMapper()
    XCTAssertEqual(mapper.contentOffsetY, vc.keyboardAvoidanceOffsetY, accuracy: 0.01)

    var dispatchedPointers: [(x: Double, y: Double, buttons: PointerButtons)] = []
    vc.onPointerEvent = { x, y, buttons in
      dispatchedPointers.append((x, y, buttons))
    }

    let testTargets: [CGPoint] = [
      CGPoint(x: 0.42, y: 0.90), // tap inside input box to move cursor
      CGPoint(x: 0.90, y: 0.92), // tap send button
      CGPoint(x: 0.50, y: 0.48), // tap visible chat message
    ]

    for target in testTargets {
      dispatchedPointers.removeAll()
      let visualPtInRoot = mapper.viewPoint(fromNormalized: target)
      vc.simulateSingleTapHandlerForTesting(atViewPoint: visualPtInRoot, timestamp: 11.0)
      let down = try XCTUnwrap(dispatchedPointers.first(where: { $0.buttons.contains(.left) }))
      let errXPt = abs(CGFloat(down.x) - target.x) * containerFrame.width
      let errYPt = abs(CGFloat(down.y) - target.y) * containerFrame.height
      XCTAssertLessThan(errXPt, 0.5, "Tap X inverse mapping error >= 0.5pt at \(target)")
      XCTAssertLessThan(errYPt, 0.5, "Tap Y inverse mapping error >= 0.5pt at \(target)")
    }

    // Verify long-press right-click inverse mapping under lift (< 0.5pt)
    dispatchedPointers.removeAll()
    let rightClickTarget = CGPoint(x: 0.35, y: 0.86)
    vc.simulateLongPressRightClickAtViewPointForTesting(mapper.viewPoint(fromNormalized: rightClickTarget))
    let rightDown = try XCTUnwrap(dispatchedPointers.first(where: { $0.buttons.contains(.right) }))
    XCTAssertLessThan(abs(CGFloat(rightDown.x) - rightClickTarget.x) * containerFrame.width, 0.5)
    XCTAssertLessThan(abs(CGFloat(rightDown.y) - rightClickTarget.y) * containerFrame.height, 0.5)

    // Verify drag inverse mapping under lift (< 0.5pt)
    dispatchedPointers.removeAll()
    let dragStart = CGPoint(x: 0.25, y: 0.88)
    let dragEnd = CGPoint(x: 0.72, y: 0.88)
    vc.simulateDragAtViewPointsForTesting(
      from: mapper.viewPoint(fromNormalized: dragStart),
      to: mapper.viewPoint(fromNormalized: dragEnd)
    )
    let firstDragDown = try XCTUnwrap(dispatchedPointers.first(where: { $0.buttons.contains(.left) }))
    let lastDragUp = try XCTUnwrap(dispatchedPointers.last(where: { $0.buttons.isEmpty }))
    XCTAssertLessThan(abs(CGFloat(firstDragDown.x) - dragStart.x) * containerFrame.width, 0.5)
    XCTAssertLessThan(abs(CGFloat(firstDragDown.y) - dragStart.y) * containerFrame.height, 0.5)
    XCTAssertLessThan(abs(CGFloat(lastDragUp.x) - dragEnd.x) * containerFrame.width, 0.5)
    XCTAssertLessThan(abs(CGFloat(lastDragUp.y) - dragEnd.y) * containerFrame.height, 0.5)

    // Trackpad hover inverse mapping under keyboard lift (< 0.5pt)
    vc.interactionMode = .trackpad
    dispatchedPointers.removeAll()
    let hoverTarget = CGPoint(x: 0.62, y: 0.82)
    let unzoomedMapper = vc.currentViewportCoordinateMapper()
    vc.performTrackpadHoverForTesting(phase: .began, viewPoint: unzoomedMapper.viewPoint(fromNormalized: hoverTarget))
    let hoverEvt = try XCTUnwrap(dispatchedPointers.last)
    XCTAssertLessThan(abs(CGFloat(hoverEvt.x) - hoverTarget.x) * containerFrame.width, 0.5)
    XCTAssertLessThan(abs(CGFloat(hoverEvt.y) - hoverTarget.y) * containerFrame.height, 0.5)
    XCTAssertLessThan(abs(vc.trackpadCursorNormalizedForTesting.x - hoverTarget.x) * containerFrame.width, 0.5)
    XCTAssertLessThan(abs(vc.trackpadCursorNormalizedForTesting.y - hoverTarget.y) * containerFrame.height, 0.5)
  }

  // MARK: - 5. Zero resizeDisplay / Zero Resize Mask Guarantee Across Full Keyboard Lifecycle

  @MainActor
  func testKeyboardShowMoveHideNeverTriggersReconfigurationOrResizeMask() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    let vc = SessionCanvasViewController()
    vc.videoScaleMode = .aspectFill
    vc.enforceLandscapeSideSafeArea = true
    vc.autoReserveBottomDockHeight = true
    vc.shouldAutoMatchViewportSize = true
    window.rootViewController = vc
    window.isHidden = false
    defer { window.isHidden = true }

    let base = window.safeAreaInsets
    vc.additionalSafeAreaInsets = UIEdgeInsets(
      top: 62 - base.top,
      left: -base.left,
      bottom: 34 - base.bottom,
      right: -base.right
    )
    window.bounds = CGRect(x: 0, y: 0, width: 402, height: 874)
    vc.view.frame = window.bounds
    vc.view.setNeedsLayout()
    vc.view.layoutIfNeeded()

    let initialContainerFrame = vc.videoContainerView.frame
    var reconfigCallbacks: [(DisplaySize, String)] = []
    vc.onViewportPixelSizeChangedWithReason = { size, reason in
      reconfigCallbacks.append((size, reason))
    }

    // 1. Show keyboard on bottom input
    let bottomInput = TextInputState(
      frame: CGRect(x: 0.05, y: 0.84, width: 0.90, height: 0.12),
      caret: CGRect(x: 0.20, y: 0.89, width: 0, height: 0.035)
    )
    vc.updateTextInputState(bottomInput, eventKind: .focus, sequence: 1, now: 1.0)
    vc.setSoftKeyboardVisible(true)
    vc.handleKeyboardFrameChangeForTesting(
      endFrameInView: CGRect(x: 0, y: 528, width: 402, height: 346),
      isHiding: false,
      duration: 0,
      now: 1.0
    )
    vc.applyViewport(reason: "viewDidLayoutSubviews")
    vc.applyViewport(reason: "viewSafeAreaInsetsDidChange")

    XCTAssertTrue(reconfigCallbacks.isEmpty, "Keyboard show must never trigger display reconfiguration")
    XCTAssertFalse(vc.isReconfiguringMaskPresented, "Keyboard show must never show resize mask")
    XCTAssertTrue(vc.viewportResizeMaskView.isHidden)
    XCTAssertEqual(vc.videoContainerView.frame, initialContainerFrame)
    XCTAssertLessThan(vc.keyboardAvoidanceOffsetY, -150)

    // 2. Receive textInputMoved (multiline wrap) + layout passes
    let wrappedInput = TextInputState(
      frame: CGRect(x: 0.05, y: 0.84, width: 0.90, height: 0.12),
      caret: CGRect(x: 0.15, y: 0.92, width: 0, height: 0.035)
    )
    vc.updateTextInputState(wrappedInput, eventKind: .moved, sequence: 2, now: 1.5)
    vc.applyViewport(reason: "viewDidLayoutSubviews")
    XCTAssertTrue(reconfigCallbacks.isEmpty)
    XCTAssertFalse(vc.isReconfiguringMaskPresented)

    // 3. Hide keyboard + layout passes
    vc.handleKeyboardFrameChangeForTesting(
      endFrameInView: CGRect(x: 0, y: 874, width: 402, height: 346),
      isHiding: true,
      duration: 0,
      now: 2.0
    )
    vc.setSoftKeyboardVisible(false)
    vc.applyViewport(reason: "viewDidLayoutSubviews")
    vc.applyViewport(reason: "viewSafeAreaInsetsDidChange")

    XCTAssertTrue(reconfigCallbacks.isEmpty, "Keyboard hide must never trigger display reconfiguration")
    XCTAssertFalse(vc.isReconfiguringMaskPresented, "Keyboard hide must never show resize mask")
    XCTAssertTrue(vc.viewportResizeMaskView.isHidden)
    XCTAssertEqual(vc.keyboardAvoidanceOffsetY, 0, accuracy: 0.01)
    XCTAssertEqual(vc.videoContainerView.frame, initialContainerFrame)

    // 4. Verify PinnaceSessionClient textInputFocus/textInputMoved sequence tracking emits zero resizeDisplay requests
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilM516Session-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let identity = try TransportIdentity.generate()
    let store = TrustedHostStore(
      service: "com.veil.client.test.m516.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    let session = PinnaceSessionClient(identity: identity, trustedStore: store)
    session.setStateForTesting(.streaming, activeHostKey: "host-m516")

    var sentControlRequests: [ControlRequest] = []
    session.onControlRequestSentForTesting = { req in
      sentControlRequests.append(req)
    }

    session.handleControlResponseForTesting(.textInputFocus(state: bottomInput))
    XCTAssertEqual(session.textInputState, bottomInput)
    XCTAssertEqual(session.lastTextInputEventKind, .focus)
    XCTAssertEqual(session.textInputEventSequence, 1)

    session.handleControlResponseForTesting(.textInputMoved(state: wrappedInput))
    XCTAssertEqual(session.textInputState, wrappedInput)
    XCTAssertEqual(session.lastTextInputEventKind, .moved)
    XCTAssertEqual(session.textInputEventSequence, 2)

    session.handleControlResponseForTesting(.textInputFocus(state: nil))
    XCTAssertNil(session.textInputState)
    XCTAssertEqual(session.lastTextInputEventKind, .focus)
    XCTAssertEqual(session.textInputEventSequence, 3)

    let resizeRequests = sentControlRequests.filter {
      if case .resizeDisplay = $0 { return true }
      return false
    }
    XCTAssertTrue(resizeRequests.isEmpty, "Text input focus/move events must never send resizeDisplay")
    XCTAssertFalse(session.isReconfiguring)
    XCTAssertFalse(session.isTransitionMaskVisible)
  }

  @MainActor
  func testPostResignSpuriousKeyboardFrameAndDidHideAlwaysRestoreBottomBar() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    let vc = SessionCanvasViewController()
    vc.videoScaleMode = .aspectFill
    vc.enforceLandscapeSideSafeArea = true
    vc.autoReserveBottomDockHeight = true
    window.rootViewController = vc
    window.isHidden = false
    defer { window.isHidden = true }

    window.bounds = CGRect(x: 0, y: 0, width: 402, height: 874)
    vc.view.frame = window.bounds
    vc.view.setNeedsLayout()
    vc.view.layoutIfNeeded()

    var systemVisibleChanges: [Bool] = []
    vc.onSystemKeyboardVisibilityChanged = { visible in
      systemVisibleChanges.append(visible)
    }

    let bottomInput = TextInputState(
      frame: CGRect(x: 0.05, y: 0.85, width: 0.90, height: 0.12),
      caret: CGRect(x: 0.25, y: 0.90, width: 0, height: 0.04)
    )
    vc.updateTextInputState(bottomInput, eventKind: .focus, sequence: 1, now: 1.0)
    vc.handleKeyboardFrameChangeForTesting(
      endFrameInView: CGRect(x: 0, y: 527, width: 402, height: 347),
      isHiding: false,
      duration: 0,
      now: 1.0
    )
    XCTAssertTrue(vc.isSystemKeyboardVisible)
    XCTAssertLessThan(vc.keyboardAvoidanceOffsetY, -150)

    // Resign keyboard and post keyboardWillHide + keyboardDidHide
    vc.setSoftKeyboardVisible(false)
    NotificationCenter.default.post(
      name: UIResponder.keyboardWillHideNotification,
      object: nil,
      userInfo: [
        UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: CGRect(x: 0, y: 874, width: 402, height: 347)),
        UIResponder.keyboardAnimationDurationUserInfoKey: NSNumber(value: 0.0),
      ]
    )
    XCTAssertFalse(vc.isSystemKeyboardVisible)
    XCTAssertEqual(vc.keyboardAvoidanceOffsetY, 0, accuracy: 0.01)

    // Spurious keyboardWillChangeFrame emitted after resign must NOT re-mark keyboard visible or hide HUD
    NotificationCenter.default.post(
      name: UIResponder.keyboardWillChangeFrameNotification,
      object: nil,
      userInfo: [
        UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: CGRect(x: 0, y: 573, width: 402, height: 301)),
        UIResponder.keyboardAnimationDurationUserInfoKey: NSNumber(value: 0.0),
      ]
    )
    XCTAssertFalse(vc.isSystemKeyboardVisible)
    XCTAssertEqual(vc.keyboardAvoidanceOffsetY, 0, accuracy: 0.01)
    XCTAssertEqual(systemVisibleChanges, [true, false])
  }

  // MARK: - 7. Soft keyboard auto-show (Item #59: every host focus raises it, not just the first)

  /// A Mac input as the host reports it: normalized `[0, 1]` fractions of the host stage, so a canvas tap point
  /// (also normalized) can be compared against it directly.
  private static let normalizedFieldA = TextInputState(
    frame: CGRect(x: 0.30, y: 0.50, width: 0.40, height: 0.05),
    caret: CGRect(x: 0.31, y: 0.51, width: 0.005, height: 0.02)
  )

  private static let macFieldA = TextInputState(
    frame: CGRect(x: 120, y: 480, width: 300, height: 28),
    caret: CGRect(x: 128, y: 484, width: 2, height: 20)
  )

  private static let macFieldB = TextInputState(
    frame: CGRect(x: 60, y: 300, width: 240, height: 28),
    caret: CGRect(x: 66, y: 304, width: 2, height: 20)
  )

  private func request(
    kind: TextInputEventKind,
    hasTextInput: Bool,
    sequence: UInt64,
    isKeyboardVisible: Bool = false,
    isOverlayPresented: Bool = false,
    isEnabled: Bool = true,
    lastHandledSequence: UInt64? = nil
  ) -> SessionKeyboardAutoShowRequest {
    SessionKeyboardAutoShowRequest(
      isEnabled: isEnabled,
      eventKind: kind,
      hasTextInput: hasTextInput,
      sequence: sequence,
      lastHandledSequence: lastHandledSequence,
      isKeyboardVisible: isKeyboardVisible,
      isOverlayPresented: isOverlayPresented
    )
  }

  func testAutoShowPolicyRaisesKeyboardOnFirstFocusEvent() {
    let decision = SessionKeyboardAutoShowPolicy.decide(
      request(kind: .focus, hasTextInput: true, sequence: 1)
    )
    XCTAssertEqual(decision, .show)
    XCTAssertTrue(decision.shouldShowKeyboard)
  }

  /// Item #59 regression: the previous `oldState == nil` gate let the keyboard open exactly once per session, so any
  /// dismissal (or a jump to another Mac field) left it dead. Every new focus must raise it again.
  func testAutoShowTriggerRaisesKeyboardAgainAfterManualDismissal() {
    var trigger = SessionKeyboardAutoShowTrigger()

    // 1. First host focus raises the keyboard.
    XCTAssertEqual(
      trigger.handle(request(kind: .focus, hasTextInput: true, sequence: 1)),
      .show
    )

    // 2. User types, then puts the keyboard away: the client hands focus back (`leaveTextInput`), the host reports the
    //    blur as a focus without text input, and the client's own keyboard is down again.
    XCTAssertEqual(
      trigger.handle(request(kind: .focus, hasTextInput: false, sequence: 2, isKeyboardVisible: true)),
      .ignore(.noTextInput)
    )

    // 3. Tapping the same Mac field again is a fresh focus: the keyboard must come back.
    XCTAssertEqual(
      trigger.handle(request(kind: .focus, hasTextInput: true, sequence: 3, isKeyboardVisible: false)),
      .show
    )

    // 4. And a fourth round still works, five times in a row.
    var sequence: UInt64 = 3
    for round in 0..<5 {
      sequence += 1
      XCTAssertEqual(
        trigger.handle(request(kind: .focus, hasTextInput: true, sequence: sequence, isKeyboardVisible: true)),
        .ignore(.alreadyVisible),
        "round \(round) while the keyboard is up must not re-raise it"
      )
      sequence += 1
      XCTAssertEqual(
        trigger.handle(request(kind: .focus, hasTextInput: false, sequence: sequence, isKeyboardVisible: true)),
        .ignore(.noTextInput)
      )
      sequence += 1
      XCTAssertEqual(
        trigger.handle(request(kind: .focus, hasTextInput: true, sequence: sequence, isKeyboardVisible: false)),
        .show,
        "round \(round) after a dismissal must raise the keyboard again"
      )
    }
  }

  func testAutoShowTriggerRaisesKeyboardWhenSwitchingBetweenMacTextFields() {
    var trigger = SessionKeyboardAutoShowTrigger()
    XCTAssertEqual(trigger.handle(request(kind: .focus, hasTextInput: true, sequence: 10)), .show)
    // Typing in field A moves the caret: no raise request, and the caret move advances the sequence.
    XCTAssertEqual(
      trigger.handle(request(kind: .moved, hasTextInput: true, sequence: 11, isKeyboardVisible: true)),
      .ignore(.notFocusEvent)
    )
    // Focus jumps to field B (the client keyboard is still down after a dismissal): raise again.
    XCTAssertEqual(
      trigger.handle(request(kind: .focus, hasTextInput: true, sequence: 12, isKeyboardVisible: false)),
      .show
    )
  }

  func testAutoShowPolicyIgnoresCaretMovesAndBlurWithoutTextInput() {
    XCTAssertEqual(
      SessionKeyboardAutoShowPolicy.decide(request(kind: .moved, hasTextInput: true, sequence: 4)),
      .ignore(.notFocusEvent)
    )
    XCTAssertEqual(
      SessionKeyboardAutoShowPolicy.decide(request(kind: .focus, hasTextInput: false, sequence: 5)),
      .ignore(.noTextInput)
    )
  }

  func testAutoShowPolicyHonoursSettingAndOverlays() {
    XCTAssertEqual(
      SessionKeyboardAutoShowPolicy.decide(
        request(kind: .focus, hasTextInput: true, sequence: 6, isEnabled: false)
      ),
      .ignore(.disabledBySetting)
    )
    XCTAssertEqual(
      SessionKeyboardAutoShowPolicy.decide(
        request(kind: .focus, hasTextInput: true, sequence: 7, isOverlayPresented: true)
      ),
      .ignore(.overlayPresented)
    )
  }

  func testAutoShowTriggerEvaluatesEachHostEventOnce() {
    var trigger = SessionKeyboardAutoShowTrigger()
    XCTAssertEqual(trigger.handle(request(kind: .focus, hasTextInput: true, sequence: 20)), .show)
    XCTAssertEqual(trigger.lastHandledSequence, 20)
    // A re-delivered event (view rebuild) must not raise the keyboard twice.
    XCTAssertEqual(
      trigger.handle(request(kind: .focus, hasTextInput: true, sequence: 20, isKeyboardVisible: false)),
      .ignore(.alreadyHandled)
    )
    // A new connection restarts the host sequence from zero.
    trigger.reset()
    XCTAssertEqual(trigger.handle(request(kind: .focus, hasTextInput: true, sequence: 1)), .show)
  }

  func testAutoShowTriggerDrivesKeyboardIntentAndHandsFocusBackOnDismissal() {
    // Mirrors SessionContainerView.handleTextInputEventForAutoShow + its effectiveKeyboardVisible observer.
    var trigger = SessionKeyboardAutoShowTrigger()
    var isKeyboardVisible = false
    var effectiveKeyboardVisible = false
    var leaveTextInputCount = 0

    func hostEvent(_ kind: TextInputEventKind, hasTextInput: Bool, sequence: UInt64) {
      let decision = trigger.handle(
        request(
          kind: kind,
          hasTextInput: hasTextInput,
          sequence: sequence,
          isKeyboardVisible: isKeyboardVisible
        )
      )
      if decision.shouldShowKeyboard {
        isKeyboardVisible = true
      }
      syncEffective()
    }

    func syncEffective() {
      let wasEffective = effectiveKeyboardVisible
      effectiveKeyboardVisible = isKeyboardVisible
      if wasEffective, !effectiveKeyboardVisible {
        leaveTextInputCount += 1
      }
    }

    hostEvent(.focus, hasTextInput: true, sequence: 1)
    XCTAssertTrue(isKeyboardVisible)
    XCTAssertEqual(leaveTextInputCount, 0)

    // User dismisses the keyboard (dismiss key / drag down): the VC reports it and the client hands focus back.
    isKeyboardVisible = false
    syncEffective()
    XCTAssertEqual(leaveTextInputCount, 1)

    hostEvent(.focus, hasTextInput: false, sequence: 2)  // host blur echo
    XCTAssertFalse(isKeyboardVisible)

    hostEvent(.focus, hasTextInput: true, sequence: 3)  // same field tapped again
    XCTAssertTrue(isKeyboardVisible)
    XCTAssertEqual(leaveTextInputCount, 1)
  }

  @MainActor
  func testLeaveTextInputSendsProtocolRequestOnlyWhileMacTextInputIsFocused() throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilM5AutoShow-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let session = PinnaceSessionClient(
      identity: try TransportIdentity.generate(),
      trustedStore: TrustedHostStore(
        service: "com.veil.client.test.m5autoshow.\(UUID().uuidString)",
        fallbackDirectory: tempDir
      )
    )
    var sent: [ControlRequest] = []
    session.onControlRequestSentForTesting = { sent.append($0) }

    // Nothing focused on the Mac: no round trip to start.
    session.leaveTextInput()
    XCTAssertTrue(sent.isEmpty)

    session.handleControlResponseForTesting(.textInputFocus(state: Self.macFieldA))
    XCTAssertNotNil(session.textInputState)

    session.leaveTextInput()
    XCTAssertEqual(sent, [.leaveTextInput])

    // Host confirming focus went away clears the state, so a further dismissal sends nothing.
    sent.removeAll()
    session.handleControlResponseForTesting(.textInputFocus(state: nil))
    XCTAssertNil(session.textInputState)
    session.leaveTextInput()
    XCTAssertTrue(sent.isEmpty)
  }

  @MainActor
  func testSoftKeyboardIntentSurvivesUntilViewIsInWindow() throws {
    let vc = SessionCanvasViewController()
    vc.loadViewIfNeeded()

    // Asked for before the view has a window: the intent is kept (and burnt off on a later run loop), so the raise is
    // retried instead of the client believing a keyboard is up that never opened.
    vc.setSoftKeyboardVisible(true)
    XCTAssertTrue(vc.isAwaitingSoftKeyboardForTesting)
    XCTAssertFalse(vc.isInputFirstResponder)

    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.rootViewController = vc
    window.isHidden = false
    defer { window.isHidden = true }
    window.makeKeyAndVisible()
    vc.viewDidAppear(false)
    XCTAssertTrue(vc.isInputFirstResponder, "viewDidAppear must raise the pending keyboard once the window exists")
    XCTAssertTrue(vc.isAwaitingSoftKeyboardForTesting)

    vc.setSoftKeyboardVisible(false)
    XCTAssertFalse(vc.isInputFirstResponder)
    XCTAssertFalse(vc.isAwaitingSoftKeyboardForTesting)
  }

  // MARK: - 8. Tap-driven auto-show (host sends no focus event for an already focused field)

  @MainActor
  func testTapInsideFocusedTextInputRaisesKeyboardWithoutAnotherFocusEvent() throws {
    let vc = SessionCanvasViewController()
    vc.loadViewIfNeeded()
    vc.isAutoShowKeyboardEnabled = true
    vc.updateTextInputState(Self.normalizedFieldA, eventKind: .focus, sequence: 1)
    XCTAssertFalse(vc.isInputFirstResponder)

    // The Mac field is still focused, so the host announces nothing at all: the tap itself is the only signal.
    let inside = CGPoint(x: Self.normalizedFieldA.frame.midX, y: Self.normalizedFieldA.frame.midY)
    vc.autoShowKeyboardIfTapLandsInFocusedTextInput(inside)
    XCTAssertTrue(vc.isAwaitingSoftKeyboardForTesting, "a tap inside the focused Mac input must raise the keyboard again")
  }

  @MainActor
  func testTapAutoShowHonoursSettingAndTextInputFrame() throws {
    let vc = SessionCanvasViewController()
    vc.loadViewIfNeeded()
    vc.updateTextInputState(Self.normalizedFieldA, eventKind: .focus, sequence: 1)

    // Setting off: nothing may pop up, however the tap lands.
    vc.isAutoShowKeyboardEnabled = false
    vc.autoShowKeyboardIfTapLandsInFocusedTextInput(
      CGPoint(x: Self.normalizedFieldA.frame.midX, y: Self.normalizedFieldA.frame.midY)
    )
    XCTAssertFalse(vc.isAwaitingSoftKeyboardForTesting)

    // Setting on but the tap misses the field (a Mac button, a scroll): the host decides, not the tap.
    vc.isAutoShowKeyboardEnabled = true
    vc.autoShowKeyboardIfTapLandsInFocusedTextInput(CGPoint(x: 0.02, y: 0.98))
    XCTAssertFalse(vc.isAwaitingSoftKeyboardForTesting)

    // No focused text input known: nothing to tap into.
    vc.updateTextInputState(nil, eventKind: .focus, sequence: 2)
    vc.autoShowKeyboardIfTapLandsInFocusedTextInput(
      CGPoint(x: Self.normalizedFieldA.frame.midX, y: Self.normalizedFieldA.frame.midY)
    )
    XCTAssertFalse(vc.isAwaitingSoftKeyboardForTesting)
  }

  @MainActor
  func testSuccessfulTapAutoShowRaisesRealFirstResponderOnceInWindow() throws {
    let vc = SessionCanvasViewController()
    vc.loadViewIfNeeded()
    vc.isAutoShowKeyboardEnabled = true
    vc.updateTextInputState(Self.normalizedFieldA, eventKind: .focus, sequence: 1)

    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.rootViewController = vc
    window.isHidden = false
    defer { window.isHidden = true }
    window.makeKeyAndVisible()
    vc.viewDidAppear(false)

    vc.autoShowKeyboardIfTapLandsInFocusedTextInput(
      CGPoint(x: Self.normalizedFieldA.frame.midX, y: Self.normalizedFieldA.frame.midY)
    )
    XCTAssertTrue(vc.isInputFirstResponder, "the tap must raise the real first responder, not just the intent")

    // Already typing: a second tap must not churn the responder.
    vc.setSoftKeyboardVisible(false)
    XCTAssertFalse(vc.isInputFirstResponder)
    vc.autoShowKeyboardIfTapLandsInFocusedTextInput(
      CGPoint(x: Self.normalizedFieldA.frame.midX, y: Self.normalizedFieldA.frame.midY)
    )
    XCTAssertTrue(vc.isInputFirstResponder)
  }

  func testLocalViewportZoomStateAnchorPreservationPanClampingSnapAndEdgeFollow() {
    let viewport = CGRect(x: 0, y: 62, width: 402, height: 723)
    let baseFit = ViewportInputCoordinateMapper(
      viewportBounds: viewport,
      hostDisplaySize: DisplaySize(width: 2560, height: 1440),
      videoDimensions: CGSize(width: 2560, height: 1440),
      scaleMode: .aspectFit
    ).baseVideoRect()

    var zoom = LocalViewportZoomState()
    XCTAssertFalse(zoom.isZoomed)
    XCTAssertEqual(zoom.badgeText, "1.0×")

    // 1. Anchor-preserving pinch + simultaneous midpoint pan within visible bounds.
    let anchorNorm = CGPoint(x: 0.72, y: 0.50)
    let startMid = CGPoint(x: baseFit.minX + anchorNorm.x * baseFit.width, y: baseFit.minY + anchorNorm.y * baseFit.height)
    let endMid = CGPoint(x: startMid.x - 16, y: startMid.y)
    zoom.applyPinchStep(
      scaleRatio: 2.0,
      previousMidpoint: startMid,
      currentMidpoint: endMid,
      viewportBounds: viewport,
      baseVideoRect: baseFit
    )
    XCTAssertTrue(zoom.isZoomed)
    XCTAssertEqual(zoom.scale, 2.0, accuracy: 0.001)
    XCTAssertEqual(zoom.badgeText, "2.0×")
    // In portrait 16:9 aspectFit at 2x, height = 452pt < 723pt viewport, so vertical pan MUST stay clamped to 0.
    XCTAssertEqual(zoom.translation.y, 0, accuracy: 0.001)
    let zoomedMapper = ViewportInputCoordinateMapper(
      viewportBounds: viewport,
      hostDisplaySize: DisplaySize(width: 2560, height: 1440),
      videoDimensions: CGSize(width: 2560, height: 1440),
      scaleMode: .aspectFit,
      contentZoomScale: zoom.scale,
      contentZoomTranslation: zoom.translation
    )
    let renderedAnchor = zoomedMapper.viewPoint(fromNormalized: anchorNorm)
    XCTAssertEqual(renderedAnchor.x, endMid.x, accuracy: 0.5)
    XCTAssertEqual(renderedAnchor.y, endMid.y, accuracy: 0.5)

    // 2. Clamp hard pan attempts against edges (never reveal black gap past viewport edges).
    zoom.applyPanDelta(CGPoint(x: 5000, y: 5000), viewportBounds: viewport, baseVideoRect: baseFit)
    let maxRightMapper = ViewportInputCoordinateMapper(
      viewportBounds: viewport,
      hostDisplaySize: DisplaySize(width: 2560, height: 1440),
      videoDimensions: CGSize(width: 2560, height: 1440),
      scaleMode: .aspectFit,
      contentZoomScale: zoom.scale,
      contentZoomTranslation: zoom.translation
    )
    XCTAssertEqual(maxRightMapper.activeVideoRect().minX, viewport.minX, accuracy: 0.5)
    XCTAssertEqual(zoom.translation.y, 0, accuracy: 0.5)

    // At 4.0x in portrait 16:9 aspectFit, height = 904pt > 723pt viewport, so vertical pan unlocks cleanly.
    zoom.applyPinchStep(
      scaleRatio: 3.0,
      previousMidpoint: CGPoint(x: viewport.midX, y: viewport.midY),
      currentMidpoint: CGPoint(x: viewport.midX, y: viewport.midY),
      viewportBounds: viewport,
      baseVideoRect: baseFit
    )
    XCTAssertEqual(zoom.scale, LocalViewportZoomState.maxScale, accuracy: 0.001)
    zoom.applyPanDelta(CGPoint(x: -5000, y: -5000), viewportBounds: viewport, baseVideoRect: baseFit)
    let cornerMapper = ViewportInputCoordinateMapper(
      viewportBounds: viewport,
      hostDisplaySize: DisplaySize(width: 2560, height: 1440),
      videoDimensions: CGSize(width: 2560, height: 1440),
      scaleMode: .aspectFit,
      contentZoomScale: zoom.scale,
      contentZoomTranslation: zoom.translation
    )
    XCTAssertEqual(cornerMapper.activeVideoRect().maxX, viewport.maxX, accuracy: 0.5)
    XCTAssertEqual(cornerMapper.activeVideoRect().maxY, viewport.maxY, accuracy: 0.5)

    // 3. Trackpad 14% edge-band auto-follow reaches opposite top-left corner smoothly.
    var didMove = false
    for _ in 0..<40 {
      if zoom.followTrackpadCursor(
        normalizedCursor: CGPoint(x: 0.0, y: 0.0),
        viewportBounds: viewport,
        baseVideoRect: baseFit
      ) {
        didMove = true
      }
    }
    XCTAssertTrue(didMove)
    let topLeftMapper = ViewportInputCoordinateMapper(
      viewportBounds: viewport,
      hostDisplaySize: DisplaySize(width: 2560, height: 1440),
      videoDimensions: CGSize(width: 2560, height: 1440),
      scaleMode: .aspectFit,
      contentZoomScale: zoom.scale,
      contentZoomTranslation: zoom.translation
    )
    XCTAssertEqual(topLeftMapper.activeVideoRect().minX, viewport.minX, accuracy: 0.5)
    XCTAssertEqual(topLeftMapper.activeVideoRect().minY, viewport.minY, accuracy: 0.5)

    // 4. Release snap threshold: > 1.04 keeps zoom; <= 1.04 resets to 1.0 / .zero.
    zoom.applyPinchStep(
      scaleRatio: 1.08 / zoom.scale,
      previousMidpoint: CGPoint(x: viewport.midX, y: viewport.midY),
      currentMidpoint: CGPoint(x: viewport.midX, y: viewport.midY),
      viewportBounds: viewport,
      baseVideoRect: baseFit
    )
    XCTAssertFalse(zoom.settleAfterPinchRelease())
    XCTAssertTrue(zoom.isZoomed)

    zoom.applyPinchStep(
      scaleRatio: 1.03 / zoom.scale,
      previousMidpoint: CGPoint(x: viewport.midX, y: viewport.midY),
      currentMidpoint: CGPoint(x: viewport.midX, y: viewport.midY),
      viewportBounds: viewport,
      baseVideoRect: baseFit
    )
    XCTAssertTrue(zoom.settleAfterPinchRelease())
    XCTAssertEqual(zoom.scale, 1.0, accuracy: 0.0001)
    XCTAssertEqual(zoom.translation, .zero)
    XCTAssertFalse(zoom.isZoomed)
  }

  @MainActor
  func testSessionCanvasLocalZoomCoordinateAlignmentAndKeyboardAvoidance() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    let vc = SessionCanvasViewController()
    vc.videoScaleMode = .aspectFit
    vc.enforceLandscapeSideSafeArea = true
    vc.autoReserveBottomDockHeight = true
    vc.activeDesktopMode = .fullDesktop
    vc.interactionMode = .touchscreen
    vc.videoView.expectedHostDisplaySize = DisplaySize(width: 2560, height: 1440)
    window.rootViewController = vc
    window.isHidden = false
    defer { window.isHidden = true }

    window.bounds = CGRect(x: 0, y: 0, width: 874, height: 402)
    vc.view.frame = window.bounds
    vc.view.setNeedsLayout()
    vc.view.layoutIfNeeded()

    var reportedZoomEvents: [(CGFloat, Bool)] = []
    vc.onViewportZoomChanged = { scale, zoomed in
      reportedZoomEvents.append((scale, zoomed))
    }
    var tappedNormalized: CGPoint?
    vc.onPointerEvent = { x, y, buttons in
      if buttons.contains(.left) {
        tappedNormalized = CGPoint(x: x, y: y)
      }
    }

    let center = CGPoint(x: vc.videoContainerView.frame.midX, y: vc.videoContainerView.frame.midY)
    vc.performLocalViewportPinchForTesting(scaleRatio: 2.5, fromMidpoint: center, toMidpoint: center)
    vc.performLocalViewportPanForTesting(delta: CGPoint(x: -110, y: -65))
    XCTAssertEqual(vc.viewportZoomScale, 2.5, accuracy: 0.001)
    XCTAssertTrue(vc.isLocalViewportZoomed)
    XCTAssertEqual(reportedZoomEvents.last?.1, true)

    // Verify rendered videoView.transform matches ViewportInputCoordinateMapper exact affine matrix.
    let expectedTransform = CGAffineTransform(
      a: vc.viewportZoomScale,
      b: 0,
      c: 0,
      d: vc.viewportZoomScale,
      tx: vc.viewportZoomTranslation.x,
      ty: vc.viewportZoomTranslation.y + vc.keyboardAvoidanceOffsetY
    )
    XCTAssertEqual(vc.videoView.transform.a, expectedTransform.a, accuracy: 0.0001)
    XCTAssertEqual(vc.videoView.transform.tx, expectedTransform.tx, accuracy: 0.05)
    XCTAssertEqual(vc.videoView.transform.ty, expectedTransform.ty, accuracy: 0.05)

    // Tap mapped through SessionCanvasViewController must land within < 0.5pt of target normalized coordinate.
    let probeNorm = CGPoint(x: 0.68, y: 0.62)
    let mapper = vc.currentViewportCoordinateMapper()
    let viewPt = mapper.viewPoint(fromNormalized: probeNorm)
    vc.simulateSingleTapHandlerForTesting(atViewPoint: viewPt)
    let actualTap = try XCTUnwrap(tappedNormalized)
    XCTAssertLessThan(abs(actualTap.x - probeNorm.x) * vc.videoContainerView.frame.width, 0.5)
    XCTAssertLessThan(abs(actualTap.y - probeNorm.y) * vc.videoContainerView.frame.height, 0.5)

    // Keyboard avoidance lifts properly while zoomed.
    let bottomInput = TextInputState(
      frame: CGRect(x: 0.2, y: 0.72, width: 0.6, height: 0.05),
      caret: CGRect(x: 0.5, y: 0.72, width: 0.0, height: 0.05)
    )
    vc.updateTextInputState(bottomInput, eventKind: .focus, sequence: 1)
    vc.handleKeyboardFrameChangeForTesting(
      endFrameInView: CGRect(x: 0, y: 202, width: 874, height: 200),
      isHiding: false,
      duration: 0
    )
    XCTAssertLessThan(vc.keyboardAvoidanceOffsetY, -10)
    XCTAssertEqual(vc.videoView.transform.ty, vc.viewportZoomTranslation.y + vc.keyboardAvoidanceOffsetY, accuracy: 0.05)

    vc.resetLocalViewportZoom(animated: false)
    XCTAssertEqual(vc.viewportZoomScale, 1.0, accuracy: 0.0001)
    XCTAssertEqual(vc.viewportZoomTranslation, .zero)
    XCTAssertFalse(vc.isLocalViewportZoomed)
    XCTAssertEqual(reportedZoomEvents.last?.1, false)
  }

  // MARK: - 9. Terminal -> Browser Bottom Bar Visibility & Keyboard/Overlay Sync Regressions

  @MainActor
  func testSetSoftKeyboardVisibleWhileBlockedRejectsRaiseAndEmitsFalse() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    let vc = SessionCanvasViewController()
    window.rootViewController = vc
    window.bounds = CGRect(x: 0, y: 0, width: 402, height: 874)
    window.isHidden = false
    defer { window.isHidden = true }
    vc.view.frame = window.bounds
    vc.view.layoutIfNeeded()

    var keyboardStates: [Bool] = []
    vc.onKeyboardStateChanged = { keyboardStates.append($0) }

    // 1. Blocked by drawer
    vc.isDrawerPresented = true
    vc.setSoftKeyboardVisible(true)
    XCTAssertFalse(vc.isAwaitingSoftKeyboard)
    XCTAssertFalse(vc.isInputFirstResponder)
    XCTAssertEqual(keyboardStates.last, false)
    vc.isDrawerPresented = false

    // 2. Blocked by overlay (e.g. native context menu / modal sheet)
    keyboardStates.removeAll()
    vc.isOverlayPresented = true
    vc.setSoftKeyboardVisible(true)
    XCTAssertFalse(vc.isAwaitingSoftKeyboard)
    XCTAssertFalse(vc.isInputFirstResponder)
    XCTAssertEqual(keyboardStates.last, false)
    vc.isOverlayPresented = false

    // 3. Blocked by screen lock
    keyboardStates.removeAll()
    vc.isScreenLocked = true
    vc.setSoftKeyboardVisible(true)
    XCTAssertFalse(vc.isAwaitingSoftKeyboard)
    XCTAssertFalse(vc.isInputFirstResponder)
    XCTAssertEqual(keyboardStates.last, false)
  }

  @MainActor
  func testBlockingStatesDismissPendingOrActiveKeyboardAndEmitStateSync() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    let vc = SessionCanvasViewController()
    window.rootViewController = vc
    window.bounds = CGRect(x: 0, y: 0, width: 402, height: 874)
    window.isHidden = false
    defer { window.isHidden = true }
    window.makeKeyAndVisible()
    vc.view.frame = window.bounds
    vc.view.layoutIfNeeded()
    vc.viewDidAppear(false)

    var keyboardStates: [Bool] = []
    var systemStates: [Bool] = []
    vc.onKeyboardStateChanged = { keyboardStates.append($0) }
    vc.onSystemKeyboardVisibilityChanged = { systemStates.append($0) }

    // Raise keyboard, simulate system frame visible, then present drawer -> must resign, clear lift, and emit false
    vc.setSoftKeyboardVisible(true)
    XCTAssertTrue(vc.isAwaitingSoftKeyboard)
    vc.handleKeyboardFrameChangeForTesting(
      endFrameInView: CGRect(x: 0, y: 528, width: 402, height: 346),
      isHiding: false,
      duration: 0,
      now: 1.0
    )
    XCTAssertTrue(vc.isSystemKeyboardVisible)

    keyboardStates.removeAll()
    systemStates.removeAll()
    vc.isDrawerPresented = true
    XCTAssertFalse(vc.isAwaitingSoftKeyboard)
    XCTAssertFalse(vc.isInputFirstResponder)
    XCTAssertFalse(vc.isSystemKeyboardVisible)
    XCTAssertFalse(keyboardStates.isEmpty)
    XCTAssertTrue(keyboardStates.allSatisfy { $0 == false })
    XCTAssertEqual(systemStates, [false])
    vc.isDrawerPresented = false

    // Pending keyboard intent (before first responder even succeeds) cleared when overlay appears
    vc.setSoftKeyboardVisible(true)
    keyboardStates.removeAll()
    vc.isOverlayPresented = true
    XCTAssertFalse(vc.isAwaitingSoftKeyboard)
    XCTAssertFalse(vc.isInputFirstResponder)
    XCTAssertFalse(keyboardStates.isEmpty)
    XCTAssertTrue(keyboardStates.allSatisfy { $0 == false })
    vc.isOverlayPresented = false

    // Active keyboard + system visible cleared when screen locks
    vc.setSoftKeyboardVisible(true)
    vc.handleKeyboardFrameChangeForTesting(
      endFrameInView: CGRect(x: 0, y: 528, width: 402, height: 346),
      isHiding: false,
      duration: 0,
      now: 2.0
    )
    keyboardStates.removeAll()
    systemStates.removeAll()
    vc.isScreenLocked = true
    XCTAssertFalse(vc.isAwaitingSoftKeyboard)
    XCTAssertFalse(vc.isInputFirstResponder)
    XCTAssertFalse(vc.isSystemKeyboardVisible)
    XCTAssertFalse(keyboardStates.isEmpty)
    XCTAssertTrue(keyboardStates.allSatisfy { $0 == false })
    XCTAssertEqual(systemStates, [false])
  }

  @MainActor
  func testKeyboardHideNotificationSyncsWhileScreenLockedOrNotFirstResponder() throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    let vc = SessionCanvasViewController()
    window.rootViewController = vc
    window.bounds = CGRect(x: 0, y: 0, width: 402, height: 874)
    window.isHidden = false
    defer { window.isHidden = true }
    vc.view.frame = window.bounds
    vc.view.layoutIfNeeded()

    var keyboardStates: [Bool] = []
    var systemStates: [Bool] = []
    vc.onKeyboardStateChanged = { keyboardStates.append($0) }
    vc.onSystemKeyboardVisibilityChanged = { systemStates.append($0) }

    // Simulate system keyboard visible while NOT first responder, then keyboardDidHide arrives (even with locked=true)
    vc.handleKeyboardFrameChangeForTesting(
      endFrameInView: CGRect(x: 0, y: 528, width: 402, height: 346),
      isHiding: false,
      duration: 0,
      now: 1.0
    )
    XCTAssertTrue(vc.isSystemKeyboardVisible)
    keyboardStates.removeAll()
    systemStates.removeAll()

    NotificationCenter.default.post(
      name: UIResponder.keyboardDidHideNotification,
      object: nil,
      userInfo: [
        UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: CGRect(x: 0, y: 874, width: 402, height: 346)),
        UIResponder.keyboardAnimationDurationUserInfoKey: NSNumber(value: 0.0),
      ]
    )

    XCTAssertFalse(vc.isSystemKeyboardVisible)
    XCTAssertEqual(systemStates, [false])
    XCTAssertEqual(keyboardStates, [false])

    // Bottom bar layout must consider itself visible once both keyboard flags clear
    XCTAssertTrue(
      SessionBottomBarLayout.isSessionBottomBarVisible(
        isStreaming: true,
        isPresentationSettled: true,
        isScreenLocked: false,
        hasModalSheet: false,
        isLibraryDrawerPresented: false,
        isKeyboardVisible: vc.isSystemKeyboardVisible || vc.isInputFirstResponder || vc.isAwaitingSoftKeyboard
      )
    )
  }
}

