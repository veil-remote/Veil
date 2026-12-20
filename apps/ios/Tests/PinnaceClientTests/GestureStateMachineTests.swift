import PinnaceProtocol
import UIKit
import XCTest
@testable import PinnaceClient

final class GestureStateMachineTests: XCTestCase {

  // MARK: - Touchscreen State Machine (7 Tests)

  func testTouchscreenSingleTapEmitsHoverPressAndDelayedRelease() {
    var sm = TouchscreenGestureStateMachine()
    let actions = sm.handleTap(at: CGPoint(x: 0.42, y: 0.68), timestamp: 10.0)

    XCTAssertEqual(sm.lastTapKind, .single)
    XCTAssertEqual(sm.state, .idle)
    XCTAssertEqual(
      actions,
      [
        .pointer(x: 0.42, y: 0.68, buttons: []),
        .pointer(x: 0.42, y: 0.68, buttons: .left),
        .delayedPointerRelease(x: 0.42, y: 0.68, delayMs: 25),
        .cursorVisual(normalized: CGPoint(x: 0.42, y: 0.68), style: .touchTap, visible: true),
      ]
    )
  }

  func testTouchscreenDoubleTapSnapsSecondTapToAnchorForHostClickCount() {
    var sm = TouchscreenGestureStateMachine()
    let first = sm.handleTap(at: CGPoint(x: 0.50, y: 0.50), timestamp: 10.0)
    XCTAssertEqual(sm.lastTapKind, .single)
    XCTAssertTrue(first.contains(.pointer(x: 0.50, y: 0.50, buttons: .left)))

    // Second tap within 0.35s and <= 0.06 normalized jitter must snap to first tap coordinate (0.50, 0.50)
    let second = sm.handleTap(at: CGPoint(x: 0.52, y: 0.51), timestamp: 10.18)
    XCTAssertEqual(sm.lastTapKind, .double)
    XCTAssertTrue(second.contains(.pointer(x: 0.50, y: 0.50, buttons: .left)))
    XCTAssertFalse(second.contains(.pointer(x: 0.52, y: 0.51, buttons: .left)))
  }

  func testTouchscreenLongPressEmitsHapticRightClickOnReleaseAndEndsCleanly() {
    var sm = TouchscreenGestureStateMachine()
    let began = sm.handleLongPress(phase: .began, at: CGPoint(x: 0.60, y: 0.35))

    // Holding for 0.5s arms long-press without prematurely emitting right-click (could still become drag)
    XCTAssertEqual(sm.state, .longPressArmed(origin: CGPoint(x: 0.60, y: 0.35), isEdgeResize: false))
    XCTAssertEqual(
      began,
      [
        .haptic(style: .light),
        .cursorVisual(normalized: CGPoint(x: 0.60, y: 0.35), style: .touchLongPress, visible: true),
      ]
    )

    // Releasing without moving beyond drag threshold emits secondary click (`辅助点按`)
    let ended = sm.handleLongPress(phase: .ended, at: CGPoint(x: 0.60, y: 0.35))
    XCTAssertEqual(sm.state, .idle)
    XCTAssertEqual(
      ended,
      [
        .haptic(style: .medium),
        .pointer(x: 0.60, y: 0.35, buttons: []),
        .pointer(x: 0.60, y: 0.35, buttons: .right),
        .delayedPointerRelease(x: 0.60, y: 0.35, delayMs: 30),
        .cursorVisual(normalized: CGPoint(x: 0.60, y: 0.35), style: .hidden, visible: false),
      ]
    )
  }

  func testTouchscreenConflictTapVsScrollVsLongPressRightClickVsLongPressDrag() {
    var sm = TouchscreenGestureStateMachine()
    let videoRect = CGRect(x: 0, y: 0, width: 400, height: 800)

    // 1. Single-finger scroll emits `.scroll` + inertia and ZERO `.pointer` clicks
    let scrollBegan = sm.handleScroll(phase: .began, anchorNormalized: CGPoint(x: 0.5, y: 0.5), translation: .zero, velocity: .zero, viewportSize: videoRect.size)
    let scrollMoved = sm.handleScroll(phase: .changed, anchorNormalized: CGPoint(x: 0.5, y: 0.5), translation: CGPoint(x: 0, y: -64), velocity: CGPoint(x: 0, y: -400), viewportSize: videoRect.size)
    let scrollEnded = sm.handleScroll(phase: .ended, anchorNormalized: CGPoint(x: 0.5, y: 0.5), translation: CGPoint(x: 0, y: -64), velocity: CGPoint(x: 0, y: -400), viewportSize: videoRect.size)
    let allScrollActions = scrollBegan + scrollMoved + scrollEnded
    XCTAssertFalse(allScrollActions.contains(where: {
      if case .pointer = $0 { return true }
      return false
    }))
    XCTAssertTrue(allScrollActions.contains(where: {
      if case .scroll(_, _, _, _, .momentumBegan) = $0 { return true }
      return false
    }))
    _ = sm.catchMomentumIfNeeded()

    // 2. Armed long-press moved < 10pt stays armed (no premature drag, no scroll), then lift emits right-click
    _ = sm.handleLongPress(phase: .began, atViewPoint: CGPoint(x: 200, y: 400), inVideoRect: videoRect)
    let smallJitter = sm.handleLongPress(phase: .changed, atViewPoint: CGPoint(x: 204, y: 403), inVideoRect: videoRect)
    XCTAssertTrue(smallJitter.isEmpty)
    guard case .longPressArmed = sm.state else {
      return XCTFail("Expected longPressArmed within 10pt tolerance")
    }
    let rightClickOnLift = sm.handleLongPress(phase: .ended, atViewPoint: CGPoint(x: 204, y: 403), inVideoRect: videoRect)
    XCTAssertTrue(rightClickOnLift.contains(.pointer(x: 0.5, y: 0.5, buttons: .right)))

    // 3. Armed long-press moved >= 10pt transitions to `.dragging` with `.left` held, ZERO `.right`, ZERO `.scroll`
    _ = sm.handleLongPress(phase: .began, atViewPoint: CGPoint(x: 200, y: 400), inVideoRect: videoRect)
    let dragStart = sm.handleLongPress(phase: .changed, atViewPoint: CGPoint(x: 260, y: 400), inVideoRect: videoRect)
    guard case .dragging = sm.state else {
      return XCTFail("Expected transition to .dragging once >= 10pt moved")
    }
    XCTAssertTrue(dragStart.contains(.pointer(x: 0.5, y: 0.5, buttons: .left)))
    XCTAssertTrue(dragStart.contains(.pointer(x: 0.65, y: 0.5, buttons: .left)))
    XCTAssertFalse(dragStart.contains(where: {
      if case .pointer(_, _, let b) = $0 { return b.contains(.right) }
      return false
    }))
    let dragEnd = sm.handleLongPress(phase: .ended, atViewPoint: CGPoint(x: 280, y: 440), inVideoRect: videoRect)
    XCTAssertEqual(sm.state, .idle)
    XCTAssertTrue(dragEnd.contains(.pointer(x: 0.7, y: 0.55, buttons: [])))
    XCTAssertFalse(dragEnd.contains(where: {
      if case .pointer(_, _, let b) = $0 { return b.contains(.right) }
      return false
    }))

    // 4. Cancelled armed long-press emits ZERO clicks
    _ = sm.handleLongPress(phase: .began, atViewPoint: CGPoint(x: 200, y: 400), inVideoRect: videoRect)
    let cancelled = sm.handleLongPress(phase: .cancelled, atViewPoint: CGPoint(x: 200, y: 400), inVideoRect: videoRect)
    XCTAssertEqual(sm.state, .idle)
    XCTAssertFalse(cancelled.contains(where: {
      if case .pointer = $0 { return true }
      return false
    }))
  }

  func testTouchscreenSingleFingerDragAndEdgeResizeSnapping() {
    var sm = TouchscreenGestureStateMachine()
    let rect = CGRect(x: 0, y: 0, width: 400, height: 800)

    // Near right edge (392pt is within 18pt edge inset) -> snaps right edge for window resize
    let began = sm.handleDrag(phase: .began, atViewPoint: CGPoint(x: 392, y: 300), inVideoRect: rect)
    guard case .dragging(let isEdgeResize, let startPoint) = sm.state else {
      return XCTFail("Expected dragging state")
    }
    XCTAssertTrue(isEdgeResize)
    XCTAssertGreaterThan(startPoint.x, 0.99)
    XCTAssertTrue(began.contains(.pointer(x: startPoint.x, y: startPoint.y, buttons: .left)))

    let changed = sm.handleDrag(phase: .changed, atViewPoint: CGPoint(x: 320, y: 300), inVideoRect: rect)
    XCTAssertTrue(changed.contains(.pointer(x: 0.80, y: 0.375, buttons: .left)))

    let ended = sm.handleDrag(phase: .ended, atViewPoint: CGPoint(x: 320, y: 300), inVideoRect: rect)
    XCTAssertEqual(sm.state, .idle)
    XCTAssertTrue(ended.contains(.pointer(x: 0.80, y: 0.375, buttons: [])))
  }

  func testTouchscreenTwoFingerScrollInertiaAndCatchOnNextTouch() {
    var sm = TouchscreenGestureStateMachine()
    let viewport = CGSize(width: 400, height: 800)
    let anchor = CGPoint(x: 0.5, y: 0.5)

    let began = sm.handleScroll(phase: .began, anchorNormalized: anchor, translation: .zero, velocity: .zero, viewportSize: viewport)
    XCTAssertEqual(began, [.scroll(x: 0.5, y: 0.5, dx: 0, dy: 0, phase: .began)])

    let changed = sm.handleScroll(
      phase: .changed,
      anchorNormalized: anchor,
      translation: CGPoint(x: 0, y: -80),
      velocity: CGPoint(x: 0, y: -600),
      viewportSize: viewport
    )
    XCTAssertEqual(changed, [.scroll(x: 0.5, y: 0.5, dx: 0, dy: -0.1, phase: .changed)])

    let ended = sm.handleScroll(
      phase: .ended,
      anchorNormalized: anchor,
      translation: CGPoint(x: 0, y: -80),
      velocity: CGPoint(x: 0, y: -600),
      viewportSize: viewport
    )
    XCTAssertEqual(sm.state, .scrollMomentum(anchor: anchor))
    XCTAssertEqual(
      ended,
      [
        .scroll(x: 0.5, y: 0.5, dx: 0, dy: 0, phase: .ended),
        .scroll(x: 0.5, y: 0.5, dx: 0, dy: -0.75, phase: .momentumBegan),
      ]
    )

    // Subsequent tap must emit momentumEnded to catch host glide first
    let tap = sm.handleTap(at: CGPoint(x: 0.3, y: 0.4), timestamp: 20.0)
    XCTAssertEqual(tap.first, .scroll(x: 0.5, y: 0.5, dx: 0, dy: 0, phase: .momentumEnded))
    XCTAssertEqual(sm.state, .idle)
  }

  func testTouchscreenPinchForwardsMagnifyWithDeadzoneClampingAndReset() {
    var sm = TouchscreenGestureStateMachine()
    let anchor1 = CGPoint(x: 0.4, y: 0.3)
    let anchor2 = CGPoint(x: 0.45, y: 0.35)

    let began = sm.handlePinch(phase: .began, anchorNormalized: anchor1, scale: 1.0)
    XCTAssertEqual(began, [.magnify(x: anchor1.x, y: anchor1.y, amount: 0, phase: .began)])
    // Within 0.01 deadzone before activation -> ignored
    XCTAssertTrue(sm.handlePinch(phase: .changed, anchorNormalized: anchor1, scale: 1.005).isEmpty)

    // Breaking deadzone emits incremental delta from initial 1.0
    let firstChanged = sm.handlePinch(phase: .changed, anchorNormalized: anchor1, scale: 1.25)
    XCTAssertEqual(firstChanged.count, 1)
    if case .magnify(let x, let y, let amount, .changed) = firstChanged[0] {
      XCTAssertEqual(x, anchor1.x, accuracy: 0.0001)
      XCTAssertEqual(y, anchor1.y, accuracy: 0.0001)
      XCTAssertEqual(amount, 0.25, accuracy: 0.0001)
    } else {
      XCTFail("Expected .magnify(.changed)")
    }

    // Subsequent frame updates anchor and clamps per-frame delta to [-0.5, 0.5]
    let clampedChanged = sm.handlePinch(phase: .changed, anchorNormalized: anchor2, scale: 2.5)
    XCTAssertEqual(clampedChanged.count, 1)
    if case .magnify(let x, let y, let amount, .changed) = clampedChanged[0] {
      XCTAssertEqual(x, anchor2.x, accuracy: 0.0001)
      XCTAssertEqual(y, anchor2.y, accuracy: 0.0001)
      XCTAssertEqual(amount, 0.5, accuracy: 0.0001)
    } else {
      XCTFail("Expected clamped .magnify(.changed)")
    }

    let ended = sm.handlePinch(phase: .ended, anchorNormalized: anchor2, scale: 2.5)
    XCTAssertEqual(ended, [.magnify(x: anchor2.x, y: anchor2.y, amount: 0, phase: .ended)])
    XCTAssertEqual(sm.state, .idle)

    // reset() mid-pinch emits .magnify(.ended)
    _ = sm.handlePinch(phase: .began, anchorNormalized: anchor1, scale: 1.0)
    let resetActions = sm.reset()
    XCTAssertEqual(sm.state, .idle)
    XCTAssertEqual(resetActions, [.magnify(x: anchor1.x, y: anchor1.y, amount: 0, phase: .ended)])
  }

  func testTouchscreenResetMidDragReleasesLeftButton() {
    var sm = TouchscreenGestureStateMachine()
    let rect = CGRect(x: 0, y: 0, width: 400, height: 800)
    _ = sm.handleDrag(phase: .began, atViewPoint: CGPoint(x: 200, y: 400), inVideoRect: rect)

    let resetActions = sm.reset()
    XCTAssertEqual(sm.state, .idle)
    XCTAssertTrue(resetActions.contains(.pointer(x: 0.5, y: 0.5, buttons: [])))
  }

  // MARK: - Trackpad State Machine (8 Tests)

  func testTrackpadRelativeMoveAccelerationAndSmoothingConvergence() {
    var sm = TrackpadGestureStateMachine()
    let viewport = CGSize(width: 400, height: 800)

    let slowMultiplier = sm.effectiveMultiplier(forSpeed: 60)
    let fastMultiplier = sm.effectiveMultiplier(forSpeed: 900)
    XCTAssertGreaterThan(fastMultiplier, slowMultiplier)

    _ = sm.handleRelativeMove(phase: .began, deltaView: .zero, velocityView: .zero, viewportSize: viewport)
    let moveActions = sm.handleRelativeMove(
      phase: .changed,
      deltaView: CGPoint(x: 80, y: 0),
      velocityView: CGPoint(x: 400, y: 0),
      viewportSize: viewport
    )

    XCTAssertGreaterThan(sm.targetCursor.x, 0.5)
    // Zero-lag displacement: smoothedCursor tracks targetCursor immediately without floaty lag
    XCTAssertEqual(sm.smoothedCursor.x, sm.targetCursor.x, accuracy: 0.000001)
    XCTAssertEqual(sm.smoothedCursor.y, sm.targetCursor.y, accuracy: 0.000001)
    XCTAssertFalse(sm.needsSmoothingUpdate)
    XCTAssertTrue(moveActions.contains(.pointer(x: sm.smoothedCursor.x, y: sm.smoothedCursor.y, buttons: [])))

    _ = sm.handleRelativeMove(phase: .ended, deltaView: .zero, velocityView: .zero, viewportSize: viewport)
    XCTAssertEqual(sm.state, .idle)

    let result = sm.advanceSmoothingStep()
    XCTAssertFalse(result.needsMoreSteps)
    XCTAssertEqual(sm.smoothedCursor.x, sm.targetCursor.x, accuracy: 0.000001)
  }

  func testTrackpadTapAndDoubleTapClickAtRelativeCursorPosition() {
    var sm = TrackpadGestureStateMachine()
    let viewport = CGSize(width: 400, height: 800)
    _ = sm.handleRelativeMove(
      phase: .changed,
      deltaView: CGPoint(x: 40, y: -80),
      velocityView: CGPoint(x: 100, y: 100),
      viewportSize: viewport
    )
    let expected = sm.targetCursor

    let tap = sm.handleTap(timestamp: 1.0)
    XCTAssertEqual(sm.lastTapKind, .single)
    XCTAssertTrue(tap.contains(.pointer(x: expected.x, y: expected.y, buttons: .left)))

    let secondTap = sm.handleTap(timestamp: 1.15)
    XCTAssertEqual(sm.lastTapKind, .double)
    XCTAssertTrue(secondTap.contains(.pointer(x: expected.x, y: expected.y, buttons: .left)))
  }

  func testTrackpadTwoFingerTapEmitsRightClickAtCursor() {
    var sm = TrackpadGestureStateMachine()
    let viewport = CGSize(width: 400, height: 800)
    _ = sm.handleRelativeMove(
      phase: .changed,
      deltaView: CGPoint(x: -60, y: 40),
      velocityView: .zero,
      viewportSize: viewport
    )
    let expected = sm.targetCursor

    let rightClick = sm.handleTwoFingerTap()
    XCTAssertEqual(
      rightClick,
      [
        .haptic(style: .light),
        .pointer(x: expected.x, y: expected.y, buttons: []),
        .pointer(x: expected.x, y: expected.y, buttons: .right),
        .delayedPointerRelease(x: expected.x, y: expected.y, delayMs: 30),
        .cursorVisual(normalized: expected, style: .trackpadClick, visible: true),
      ]
    )
  }

  func testTrackpadThreeFingerDragHoldsLeftButtonMovesAndReleases() {
    var sm = TrackpadGestureStateMachine()
    let viewport = CGSize(width: 400, height: 800)

    let began = sm.handleThreeFingerDrag(phase: .began, deltaView: .zero, velocityView: .zero, viewportSize: viewport)
    XCTAssertEqual(sm.state, .threeFingerDragging)
    XCTAssertTrue(began.contains(.pointer(x: 0.5, y: 0.5, buttons: .left)))

    let moved = sm.handleThreeFingerDrag(
      phase: .changed,
      deltaView: CGPoint(x: 60, y: 40),
      velocityView: CGPoint(x: 180, y: 120),
      viewportSize: viewport
    )
    XCTAssertEqual(sm.state, .threeFingerDragging)
    XCTAssertGreaterThan(sm.smoothedCursor.x, 0.5)
    XCTAssertGreaterThan(sm.smoothedCursor.y, 0.5)
    XCTAssertTrue(moved.contains(.pointer(x: sm.smoothedCursor.x, y: sm.smoothedCursor.y, buttons: .left)))

    let ended = sm.handleThreeFingerDrag(phase: .ended, deltaView: .zero, velocityView: .zero, viewportSize: viewport)
    XCTAssertEqual(sm.state, .idle)
    XCTAssertTrue(ended.contains(.pointer(x: sm.targetCursor.x, y: sm.targetCursor.y, buttons: [])))
  }

  func testTrackpadHoverHighlightsInsideContentAndBlocksHUDPenetration() {
    var sm = TrackpadGestureStateMachine()
    let videoRect = CGRect(x: 0, y: 0, width: 400, height: 800)
    let hudRect = CGRect(x: 0, y: 0, width: 400, height: 84)

    let contentHover = sm.handleHover(
      phase: .changed,
      viewPoint: CGPoint(x: 200, y: 400),
      inVideoRect: videoRect,
      excludedViewRects: [hudRect]
    )
    XCTAssertTrue(sm.isHoveringContent)
    XCTAssertTrue(sm.isHoverHighlighted)
    XCTAssertTrue(sm.isPointerVisible)
    XCTAssertTrue(contentHover.contains(.pointer(x: 0.5, y: 0.5, buttons: [])))

    // Entering HUD area must hide pointer & emit ZERO pointer events (no penetration)
    let hudHover = sm.handleHover(
      phase: .changed,
      viewPoint: CGPoint(x: 150, y: 30),
      inVideoRect: videoRect,
      excludedViewRects: [hudRect]
    )
    XCTAssertFalse(sm.isHoveringContent)
    XCTAssertFalse(sm.isHoverHighlighted)
    XCTAssertFalse(sm.isPointerVisible)
    XCTAssertFalse(hudHover.contains(where: {
      if case .pointer = $0 { return true }
      return false
    }))
    XCTAssertEqual(hudHover, [.cursorVisual(normalized: CGPoint(x: 0.5, y: 0.5), style: .hidden, visible: false)])
  }

  func testTrackpadTwoFingerScrollInertiaAndMomentumCatch() {
    var sm = TrackpadGestureStateMachine()
    let viewport = CGSize(width: 400, height: 800)

    _ = sm.handleScroll(phase: .began, translation: .zero, velocity: .zero, viewportSize: viewport)
    _ = sm.handleScroll(phase: .changed, translation: CGPoint(x: 20, y: 40), velocity: CGPoint(x: 0, y: 500), viewportSize: viewport)
    let ended = sm.handleScroll(phase: .ended, translation: CGPoint(x: 20, y: 40), velocity: CGPoint(x: 0, y: 500), viewportSize: viewport)

    XCTAssertEqual(sm.state, .scrollMomentum)
    XCTAssertTrue(ended.contains(.scroll(x: 0.5, y: 0.5, dx: 0, dy: 0.625, phase: .momentumBegan)))

    let catchActions = sm.handleTwoFingerTap()
    XCTAssertEqual(catchActions.first, .scroll(x: 0.5, y: 0.5, dx: 0, dy: 0, phase: .momentumEnded))
    XCTAssertEqual(sm.state, .idle)
  }

  func testTrackpadPinchSendsNativeMagnifyAtCursor() {
    var sm = TrackpadGestureStateMachine()
    let began = sm.handlePinch(phase: .began, scale: 1.0)
    XCTAssertEqual(sm.state, .magnifying)
    XCTAssertEqual(began, [.magnify(x: 0.5, y: 0.5, amount: 0, phase: .began)])

    let changed = sm.handlePinch(phase: .changed, scale: 1.25)
    XCTAssertEqual(changed, [.magnify(x: 0.5, y: 0.5, amount: 0.25, phase: .changed)])

    let ended = sm.handlePinch(phase: .ended, scale: 1.25)
    XCTAssertEqual(sm.state, .idle)
    XCTAssertEqual(ended, [.magnify(x: 0.5, y: 0.5, amount: 0, phase: .ended)])
  }

  func testTrackpadHidePointerAndResetMidThreeFingerDrag() {
    var sm = TrackpadGestureStateMachine()
    let hideActions = sm.setPointerHiddenByUser(true)
    XCTAssertFalse(sm.isPointerVisible)
    XCTAssertEqual(hideActions, [.cursorVisual(normalized: CGPoint(x: 0.5, y: 0.5), style: .trackpadHover, visible: false)])

    let viewport = CGSize(width: 400, height: 800)
    _ = sm.handleThreeFingerDrag(phase: .began, deltaView: .zero, velocityView: .zero, viewportSize: viewport)
    let resetActions = sm.reset()
    XCTAssertEqual(sm.state, .idle)
    XCTAssertTrue(resetActions.contains(.pointer(x: 0.5, y: 0.5, buttons: [])))
  }

  // MARK: - Per-Device Storage & ViewController Integration (2 Tests)

  @MainActor
  func testPerDeviceInteractionModePersistenceAcrossDevices() throws {
    let suiteName = "com.veil.client.tests.settings.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defaults.removePersistentDomain(forName: suiteName)
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let settings = AppSettings(defaults: defaults)
    XCTAssertEqual(settings.interactionMode, .touchscreen)
    XCTAssertEqual(settings.interactionMode(for: "mac-a"), .touchscreen)
    XCTAssertEqual(settings.interactionMode(for: "mac-b"), .touchscreen)

    // Setting mode for Mac A must not affect Mac B or global default
    settings.setInteractionMode(.trackpad, for: "mac-a")
    XCTAssertEqual(settings.interactionMode(for: "mac-a"), .trackpad)
    XCTAssertEqual(settings.interactionMode(for: "mac-b"), .touchscreen)
    XCTAssertEqual(settings.interactionMode, .touchscreen)

    // Reload from same UserDefaults verifies persistence
    let reloaded = AppSettings(defaults: defaults)
    XCTAssertEqual(reloaded.interactionMode(for: "mac-a"), .trackpad)
    XCTAssertEqual(reloaded.interactionMode(for: "mac-b"), .touchscreen)

    // TrustedHostStore per-device field roundtrip
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VeilHostMode-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let trustStore = TrustedHostStore(
      service: "com.veil.client.test.mode.\(UUID().uuidString)",
      fallbackDirectory: tempDir
    )
    try trustStore.upsert(
      TrustedHost(
        hostKey: "mac-c",
        name: "Mac Studio",
        addresses: [HostEndpoint(host: "127.0.0.1")],
        interactionMode: nil
      )
    )
    try trustStore.updateInteractionMode(hostKey: "mac-c", mode: .trackpad)
    XCTAssertEqual(trustStore.host(forKey: "mac-c")?.interactionMode, .trackpad)

    reloaded.hydrateDeviceModes(from: trustStore.all())
    XCTAssertEqual(reloaded.interactionMode(for: "mac-c"), .trackpad)
  }

  @MainActor
  func testSessionCanvasViewControllerModeSwitchRecognizersAndOverlay() {
    let vc = SessionCanvasViewController()
    vc.loadViewIfNeeded()
    vc.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
    vc.view.layoutIfNeeded()

    var sentPointers: [(Double, Double, PointerButtons)] = []
    vc.onPointerEvent = { x, y, buttons in
      sentPointers.append((x, y, buttons))
    }

    // Initially Touchscreen mode: long-press enabled for right-click/drag, 1-finger pan scrolls, 2-finger scroll disabled
    XCTAssertEqual(vc.interactionMode, .touchscreen)
    XCTAssertTrue(vc.longPressRecognizerForTesting.isEnabled)
    XCTAssertFalse(vc.twoFingerScrollRecognizerForTesting.isEnabled)
    XCTAssertFalse(vc.threeFingerDragRecognizerForTesting.isEnabled)
    XCTAssertFalse(vc.isTrackpadPointerVisibleForTesting)

    // Verify tap vs pan vs long-press conflict dependencies in UIKit recognizers
    XCTAssertTrue(vc.gestureRecognizer(vc.singleTapRecognizerForTesting, shouldRequireFailureOf: vc.oneFingerPanRecognizerForTesting))
    XCTAssertTrue(vc.gestureRecognizer(vc.singleTapRecognizerForTesting, shouldRequireFailureOf: vc.longPressRecognizerForTesting))
    XCTAssertTrue(vc.gestureRecognizer(vc.twoFingerTapRecognizerForTesting, shouldRequireFailureOf: vc.twoFingerScrollRecognizerForTesting))
    XCTAssertTrue(vc.gestureRecognizer(vc.twoFingerTapRecognizerForTesting, shouldRequireFailureOf: vc.pinchRecognizerForTesting))
    XCTAssertTrue(vc.gestureRecognizer(vc.twoFingerTapRecognizerForTesting, shouldRequireFailureOf: vc.twoFingerDoubleTapRecognizerForTesting))

    // Switch to Trackpad mode: long-press stays enabled for single-finger drag, 2-finger scroll enabled
    vc.interactionMode = .trackpad
    XCTAssertTrue(vc.longPressRecognizerForTesting.isEnabled)
    XCTAssertTrue(vc.twoFingerScrollRecognizerForTesting.isEnabled)
    XCTAssertTrue(vc.threeFingerDragRecognizerForTesting.isEnabled)
    XCTAssertTrue(vc.twoFingerTapRecognizerForTesting.isEnabled)
    XCTAssertTrue(vc.isTrackpadPointerVisibleForTesting)

    vc.performTrackpadMoveForTesting(deltaView: CGPoint(x: 60, y: 0), velocityView: CGPoint(x: 200, y: 0))
    XCTAssertGreaterThan(vc.trackpadCursorNormalizedForTesting.x, 0.5)
    vc.performTrackpadRightClickForTesting()
    XCTAssertTrue(sentPointers.contains(where: { $0.2 == .right }))

    // Single-finger long-press drag in Trackpad mode holds left button at relative cursor & releases cleanly
    vc.performTrackpadLongPressDragForTesting(deltaView: CGPoint(x: 40, y: 20))
    XCTAssertTrue(sentPointers.contains(where: { $0.2 == .left }))
    XCTAssertEqual(vc.trackpadStateForTesting, .idle)

    // HUD exclusion blocks hover penetration
    vc.excludedHUDRects = [CGRect(x: 0, y: 0, width: 400, height: 90)]
    let countBeforeHUDHover = sentPointers.count
    vc.performTrackpadHoverForTesting(phase: .changed, viewPoint: CGPoint(x: 120, y: 30))
    XCTAssertEqual(sentPointers.count, countBeforeHUDHover)
    XCTAssertFalse(vc.isTrackpadPointerVisibleForTesting)

    // Hide pointer toggle while in trackpad mode
    vc.performTrackpadHoverForTesting(phase: .changed, viewPoint: CGPoint(x: 200, y: 400))
    XCTAssertTrue(vc.isTrackpadPointerVisibleForTesting)
    vc.isTrackpadPointerHidden = true
    XCTAssertFalse(vc.isTrackpadPointerVisibleForTesting)
  }

  func testTrackpadConflictScrollSuppressedDuringMagnifyAndLongPressDrag() {
    var sm = TrackpadGestureStateMachine()
    let viewport = CGSize(width: 400, height: 800)

    // 1. Scroll is suppressed while magnifying
    _ = sm.handlePinch(phase: .began, scale: 1.0)
    XCTAssertEqual(sm.state, .magnifying)
    XCTAssertTrue(sm.handleScroll(phase: .began, translation: .zero, velocity: .zero, viewportSize: viewport).isEmpty)
    _ = sm.handlePinch(phase: .ended, scale: 1.0)

    // 2. Single-finger long-press drag holds left button and suppresses scroll until released
    let dragBegan = sm.handleLongPressDrag(phase: .began, deltaView: .zero, velocityView: .zero, viewportSize: viewport)
    XCTAssertEqual(sm.state, .longPressDragging)
    XCTAssertTrue(dragBegan.contains(.pointer(x: 0.5, y: 0.5, buttons: .left)))
    XCTAssertTrue(sm.handleScroll(phase: .began, translation: .zero, velocity: .zero, viewportSize: viewport).isEmpty)

    let dragMoved = sm.handleLongPressDrag(phase: .changed, deltaView: CGPoint(x: 50, y: 20), velocityView: .zero, viewportSize: viewport)
    XCTAssertTrue(dragMoved.contains(.pointer(x: sm.smoothedCursor.x, y: sm.smoothedCursor.y, buttons: .left)))

    let dragEnded = sm.handleLongPressDrag(phase: .ended, deltaView: .zero, velocityView: .zero, viewportSize: viewport)
    XCTAssertEqual(sm.state, .idle)
    XCTAssertTrue(dragEnded.contains(.pointer(x: sm.targetCursor.x, y: sm.targetCursor.y, buttons: [])))
  }

  // MARK: - M3-B Trackpad Single-Tap Left Click Regression Guards (3 Tests)

  @MainActor
  func testTrackpadSingleTapEmitsLeftClickNeverRightClickAndBlocksDirectTouchSecondaryClick() {
    let vc = SessionCanvasViewController()
    vc.loadViewIfNeeded()
    vc.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
    vc.view.layoutIfNeeded()

    var sentPointers: [(Double, Double, PointerButtons)] = []
    vc.onPointerEvent = { x, y, buttons in
      sentPointers.append((x, y, buttons))
    }

    // Secondary-click gesture must be strictly restricted to indirect pointers (mouse/trackpad hardware),
    // never direct finger touches, so single-finger tap in trackpad mode can never fire right-click.
    let secondaryAllowed = vc.secondaryClickRecognizerForTesting.allowedTouchTypes
    XCTAssertEqual(secondaryAllowed, [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)])
    XCTAssertFalse(secondaryAllowed.contains(NSNumber(value: UITouch.TouchType.direct.rawValue)))

    vc.interactionMode = .trackpad
    vc.performTrackpadMoveForTesting(deltaView: CGPoint(x: 40, y: -60), velocityView: CGPoint(x: 150, y: 150))
    sentPointers.removeAll()

    vc.simulateSingleTapHandlerForTesting(atViewPoint: CGPoint(x: 80, y: 700), timestamp: 10.0)
    XCTAssertTrue(sentPointers.contains(where: { $0.2 == .left }))
    XCTAssertFalse(sentPointers.contains(where: { $0.2.contains(.right) }))
  }

  @MainActor
  func testTrackpadDoubleTapEmitsTwoLeftClicksNeverRightClick() {
    let vc = SessionCanvasViewController()
    vc.loadViewIfNeeded()
    vc.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
    vc.view.layoutIfNeeded()

    var sentPointers: [(Double, Double, PointerButtons)] = []
    vc.onPointerEvent = { x, y, buttons in
      sentPointers.append((x, y, buttons))
    }

    vc.interactionMode = .trackpad
    vc.performTrackpadMoveForTesting(deltaView: CGPoint(x: 50, y: -90), velocityView: CGPoint(x: 180, y: 180))
    let expected = vc.trackpadCursorNormalizedForTesting
    sentPointers.removeAll()

    vc.simulateSingleTapHandlerForTesting(atViewPoint: CGPoint(x: 120, y: 650), timestamp: 20.0)
    vc.simulateSingleTapHandlerForTesting(atViewPoint: CGPoint(x: 120, y: 650), timestamp: 20.16)

    let leftClicks = sentPointers.filter { $0.2 == .left }
    XCTAssertEqual(leftClicks.count, 2)
    XCTAssertFalse(sentPointers.contains(where: { $0.2.contains(.right) }))
    XCTAssertEqual(leftClicks[0].0, expected.x, accuracy: 0.002)
    XCTAssertEqual(leftClicks[0].1, expected.y, accuracy: 0.002)
    XCTAssertEqual(leftClicks[1].0, expected.x, accuracy: 0.002)
    XCTAssertEqual(leftClicks[1].1, expected.y, accuracy: 0.002)
  }

  @MainActor
  func testTrackpadTapClicksAtRelativePointerPositionDecoupledFromFingerLocation() {
    let vc = SessionCanvasViewController()
    vc.loadViewIfNeeded()
    vc.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
    vc.view.layoutIfNeeded()

    var sentPointers: [(Double, Double, PointerButtons)] = []
    vc.onPointerEvent = { x, y, buttons in
      sentPointers.append((x, y, buttons))
    }

    vc.interactionMode = .trackpad
    vc.performTrackpadMoveForTesting(deltaView: CGPoint(x: 85, y: -140), velocityView: CGPoint(x: 240, y: 240))
    let pointerPos = vc.trackpadCursorNormalizedForTesting
    XCTAssertGreaterThan(pointerPos.x, 0.65)
    XCTAssertLessThan(pointerPos.y, 0.35)
    sentPointers.removeAll()

    // Tap at bottom-left corner (0.10, 0.925): click must land on relative pointer (top-right), NOT finger location.
    let distantFingerPoint = CGPoint(x: 40, y: 740)
    vc.simulateSingleTapHandlerForTesting(atViewPoint: distantFingerPoint, timestamp: 30.0)
    let leftClick = try? XCTUnwrap(sentPointers.first(where: { $0.2 == .left }))
    XCTAssertNotNil(leftClick)
    if let leftClick {
      XCTAssertEqual(leftClick.0, pointerPos.x, accuracy: 0.002)
      XCTAssertEqual(leftClick.1, pointerPos.y, accuracy: 0.002)
      XCTAssertGreaterThan(hypot(leftClick.0 - 0.10, leftClick.1 - 0.925), 0.4)
    }
    XCTAssertFalse(sentPointers.contains(where: { $0.2.contains(.right) }))

    // Two-finger tap remains the exclusive touch gesture for right-click at pointer position.
    sentPointers.removeAll()
    vc.performTrackpadRightClickForTesting()
    let rightClick = sentPointers.first(where: { $0.2 == .right })
    XCTAssertNotNil(rightClick)
    if let rightClick {
      XCTAssertEqual(rightClick.0, pointerPos.x, accuracy: 0.002)
      XCTAssertEqual(rightClick.1, pointerPos.y, accuracy: 0.002)
    }

    // Long-press drag continues to drag with left button and never emits right-click.
    sentPointers.removeAll()
    vc.performTrackpadLongPressDragForTesting(deltaView: CGPoint(x: 30, y: 30))
    XCTAssertTrue(sentPointers.contains(where: { $0.2 == .left }))
    XCTAssertFalse(sentPointers.contains(where: { $0.2.contains(.right) }))
  }

  // MARK: - 12 Mac Trackpad Gestures Upgrade Tests

  func testTrackpadThreeFingerDragDelayedReleaseAndActiveScrollTermination() {
    var sm = TrackpadGestureStateMachine()
    let viewport = CGSize(width: 400, height: 800)

    _ = sm.handleScroll(phase: .began, translation: .zero, velocity: .zero, viewportSize: viewport)
    _ = sm.handleScroll(phase: .changed, translation: CGPoint(x: 0, y: -24), velocity: .zero, viewportSize: viewport)

    let began = sm.handleThreeFingerDrag(
      phase: .began,
      deltaView: .zero,
      velocityView: .zero,
      viewportSize: viewport,
      releaseDelayMs: 28
    )
    XCTAssertTrue(sm.isDragging)
    XCTAssertEqual(sm.state, .threeFingerDragging)
    XCTAssertTrue(began.contains(.scroll(x: 0.5, y: 0.5, dx: 0, dy: 0, phase: .ended)))
    XCTAssertTrue(began.contains(.pointer(x: 0.5, y: 0.5, buttons: .left)))

    let moved = sm.handleThreeFingerDrag(
      phase: .changed,
      deltaView: CGPoint(x: 40, y: 20),
      velocityView: CGPoint(x: 100, y: 50),
      viewportSize: viewport,
      releaseDelayMs: 28
    )
    XCTAssertTrue(moved.contains(where: {
      if case .pointer(_, _, let buttons) = $0 { return buttons == .left }
      return false
    }))

    let ended = sm.handleThreeFingerDrag(
      phase: .ended,
      deltaView: .zero,
      velocityView: .zero,
      viewportSize: viewport,
      releaseDelayMs: 28
    )
    XCTAssertEqual(sm.state, .idle)
    XCTAssertTrue(ended.contains(where: {
      if case .delayedPointerRelease(_, _, let delayMs) = $0 { return delayMs == 28 }
      return false
    }))
    XCTAssertFalse(ended.contains(where: {
      if case .pointer(_, _, let buttons) = $0 { return buttons.isEmpty }
      return false
    }))
  }

  func testTrackpadTwoFingerDoubleTapSmartZoomTogglesAndResetsOnPinch() {
    var sm = TrackpadGestureStateMachine()

    let zoomIn = sm.handleTwoFingerDoubleTapSmartZoom()
    XCTAssertTrue(sm.isSmartZoomedIn)
    XCTAssertEqual(
      zoomIn,
      [
        .haptic(style: .light),
        .magnify(x: 0.5, y: 0.5, amount: 0, phase: .began),
        .magnify(x: 0.5, y: 0.5, amount: 0.18, phase: .changed),
        .magnify(x: 0.5, y: 0.5, amount: 0.17, phase: .changed),
        .magnify(x: 0.5, y: 0.5, amount: 0, phase: .ended),
        .cursorVisual(normalized: CGPoint(x: 0.5, y: 0.5), style: .trackpadHover, visible: true),
      ]
    )

    let zoomOut = sm.handleTwoFingerDoubleTapSmartZoom()
    XCTAssertFalse(sm.isSmartZoomedIn)
    XCTAssertTrue(zoomOut.contains(.magnify(x: 0.5, y: 0.5, amount: -0.18, phase: .changed)))
    XCTAssertTrue(zoomOut.contains(.magnify(x: 0.5, y: 0.5, amount: -0.17, phase: .changed)))

    _ = sm.handleTwoFingerDoubleTapSmartZoom()
    XCTAssertTrue(sm.isSmartZoomedIn)
    _ = sm.handlePinch(phase: .began, scale: 1.0)
    XCTAssertFalse(sm.isSmartZoomedIn)
  }

  func testTrackpadTwoFingerRotationStepDeadzoneAndPinchMutex() {
    var sm = TrackpadGestureStateMachine()

    XCTAssertTrue(sm.handleRotation(phase: .began, rotationRadians: 0).isEmpty)

    // Sub-threshold wiggle stays inside 16deg deadzone
    let subThreshold = sm.handleRotation(phase: .changed, rotationRadians: 0.20)
    XCTAssertTrue(subThreshold.isEmpty)
    XCTAssertEqual(sm.state, .idle)

    // Crossing clockwise step threshold emits Cmd+R
    let cwActions = sm.handleRotation(phase: .changed, rotationRadians: 0.85)
    XCTAssertEqual(sm.state, .rotating)
    XCTAssertEqual(
      cwActions,
      [
        .haptic(style: .light),
        .keyCombo(modifiers: [Keysym.commandLeft], keysym: UInt32(UnicodeScalar("r").value)),
      ]
    )
    // Pinch yields while rotating
    XCTAssertTrue(sm.handlePinch(phase: .began, scale: 1.1).isEmpty)
    _ = sm.handleRotation(phase: .ended, rotationRadians: 0.85)
    XCTAssertEqual(sm.state, .idle)

    // Counter-clockwise step emits Cmd+L
    _ = sm.handleRotation(phase: .began, rotationRadians: 0)
    let ccwActions = sm.handleRotation(phase: .changed, rotationRadians: -0.90)
    XCTAssertEqual(
      ccwActions,
      [
        .haptic(style: .light),
        .keyCombo(modifiers: [Keysym.commandLeft], keysym: UInt32(UnicodeScalar("l").value)),
      ]
    )
    _ = sm.handleRotation(phase: .ended, rotationRadians: -0.90)

    // Large pinch delta suppresses entering rotation
    _ = sm.handleRotation(phase: .began, rotationRadians: 0, pinchScaleDelta: 0.20)
    let blockedByPinch = sm.handleRotation(phase: .changed, rotationRadians: 0.90, pinchScaleDelta: 0.20)
    XCTAssertTrue(blockedByPinch.isEmpty)
  }

  func testTrackpadFourFingerGesturesAndCooldown() {
    var sm = TrackpadGestureStateMachine()
    let basePoints = [
      CGPoint(x: 160, y: 400),
      CGPoint(x: 190, y: 390),
      CGPoint(x: 220, y: 390),
      CGPoint(x: 250, y: 410),
    ]

    // Mission Control (swipe up)
    _ = sm.handleFourFingerGesture(phase: .began, touchPoints: basePoints, timestamp: 1.0)
    let missionControl = sm.handleFourFingerGesture(
      phase: .changed,
      touchPoints: basePoints.map { CGPoint(x: $0.x, y: $0.y - 60) },
      timestamp: 1.1
    )
    XCTAssertEqual(sm.lastFourFingerGestureKind, .missionControl)
    XCTAssertEqual(
      missionControl,
      [.haptic(style: .light), .keyCombo(modifiers: [Keysym.controlLeft], keysym: Keysym.up)]
    )
    _ = sm.handleFourFingerGesture(phase: .ended, touchPoints: basePoints, timestamp: 1.2)

    // Inside cooldown (< 0.38s from 1.1) must not re-fire
    _ = sm.handleFourFingerGesture(phase: .began, touchPoints: basePoints, timestamp: 1.25)
    let suppressed = sm.handleFourFingerGesture(
      phase: .changed,
      touchPoints: basePoints.map { CGPoint(x: $0.x, y: $0.y + 60) },
      timestamp: 1.30
    )
    XCTAssertTrue(suppressed.isEmpty)
    _ = sm.handleFourFingerGesture(phase: .ended, touchPoints: basePoints, timestamp: 1.35)

    // App Expose (swipe down after cooldown)
    _ = sm.handleFourFingerGesture(phase: .began, touchPoints: basePoints, timestamp: 2.0)
    let appExpose = sm.handleFourFingerGesture(
      phase: .changed,
      touchPoints: basePoints.map { CGPoint(x: $0.x, y: $0.y + 60) },
      timestamp: 2.1
    )
    XCTAssertEqual(sm.lastFourFingerGestureKind, .appExpose)
    XCTAssertTrue(appExpose.contains(.keyCombo(modifiers: [Keysym.controlLeft], keysym: Keysym.down)))
    _ = sm.handleFourFingerGesture(phase: .ended, touchPoints: basePoints, timestamp: 2.2)

    // Space Next (swipe left) & Space Previous (swipe right)
    _ = sm.handleFourFingerGesture(phase: .began, touchPoints: basePoints, timestamp: 3.0)
    let spaceNext = sm.handleFourFingerGesture(
      phase: .changed,
      touchPoints: basePoints.map { CGPoint(x: $0.x - 70, y: $0.y) },
      timestamp: 3.1
    )
    XCTAssertEqual(sm.lastFourFingerGestureKind, .spaceNext)
    XCTAssertTrue(spaceNext.contains(.keyCombo(modifiers: [Keysym.controlLeft], keysym: Keysym.right)))
    _ = sm.handleFourFingerGesture(phase: .ended, touchPoints: basePoints, timestamp: 3.2)

    _ = sm.handleFourFingerGesture(phase: .began, touchPoints: basePoints, timestamp: 4.0)
    let spacePrev = sm.handleFourFingerGesture(
      phase: .changed,
      touchPoints: basePoints.map { CGPoint(x: $0.x + 70, y: $0.y) },
      timestamp: 4.1
    )
    XCTAssertEqual(sm.lastFourFingerGestureKind, .spacePrevious)
    XCTAssertTrue(spacePrev.contains(.keyCombo(modifiers: [Keysym.controlLeft], keysym: Keysym.left)))
    _ = sm.handleFourFingerGesture(phase: .ended, touchPoints: basePoints, timestamp: 4.2)

    // Thumb + 3 fingers spread -> Show Desktop (F11)
    let compactSquare = [
      CGPoint(x: 160, y: 360),
      CGPoint(x: 240, y: 360),
      CGPoint(x: 160, y: 440),
      CGPoint(x: 240, y: 440),
    ]
    let wideSquare = [
      CGPoint(x: 110, y: 310),
      CGPoint(x: 290, y: 310),
      CGPoint(x: 110, y: 490),
      CGPoint(x: 290, y: 490),
    ]
    _ = sm.handleFourFingerGesture(phase: .began, touchPoints: compactSquare, timestamp: 5.0)
    let showDesktop = sm.handleFourFingerGesture(phase: .changed, touchPoints: wideSquare, timestamp: 5.1)
    XCTAssertEqual(sm.lastFourFingerGestureKind, .showDesktop)
    XCTAssertTrue(showDesktop.contains(.keyCombo(modifiers: [], keysym: Keysym.f11)))
    _ = sm.handleFourFingerGesture(phase: .ended, touchPoints: wideSquare, timestamp: 5.2)

    // Pinch back together -> Restore Desktop (F11)
    _ = sm.handleFourFingerGesture(phase: .began, touchPoints: wideSquare, timestamp: 6.0)
    let restoreDesktop = sm.handleFourFingerGesture(phase: .changed, touchPoints: compactSquare, timestamp: 6.1)
    XCTAssertEqual(sm.lastFourFingerGestureKind, .restoreDesktop)
    XCTAssertTrue(restoreDesktop.contains(.keyCombo(modifiers: [], keysym: Keysym.f11)))
    _ = sm.handleFourFingerGesture(phase: .ended, touchPoints: compactSquare, timestamp: 6.2)
  }

  func testTrackpadRightEdgeInwardSwipeAndVerticalScrollFallthrough() {
    var sm = TrackpadGestureStateMachine()
    let trailingEdgeX: CGFloat = 386

    // Inside edge band [338...410] swiping left triggers Notification Center gesture
    let began = sm.handleTwoFingerRightEdgeSwipe(
      phase: .began,
      touchPoints: [CGPoint(x: 372, y: 400), CGPoint(x: 376, y: 440)],
      translation: .zero,
      trailingEdgeX: trailingEdgeX
    )
    XCTAssertEqual(began.result, .tracking)
    let triggered = sm.handleTwoFingerRightEdgeSwipe(
      phase: .changed,
      touchPoints: [],
      translation: CGPoint(x: -60, y: 4),
      trailingEdgeX: trailingEdgeX
    )
    XCTAssertEqual(triggered.result, .triggeredNotificationCenter)
    XCTAssertEqual(triggered.actions, [.haptic(style: .light)])
    _ = sm.handleTwoFingerRightEdgeSwipe(phase: .ended, touchPoints: [], translation: .zero, trailingEdgeX: trailingEdgeX)
    XCTAssertEqual(sm.state, .idle)

    // Vertical movement cancels cleanly back into normal scroll
    _ = sm.handleTwoFingerRightEdgeSwipe(
      phase: .began,
      touchPoints: [CGPoint(x: 370, y: 400), CGPoint(x: 375, y: 440)],
      translation: .zero,
      trailingEdgeX: trailingEdgeX
    )
    let verticalCancel = sm.handleTwoFingerRightEdgeSwipe(
      phase: .changed,
      touchPoints: [],
      translation: CGPoint(x: -4, y: 24),
      trailingEdgeX: trailingEdgeX
    )
    XCTAssertEqual(verticalCancel.result, .cancelled)

    // Touches far from edge return .notEdgeGesture
    let nonEdge = sm.handleTwoFingerRightEdgeSwipe(
      phase: .began,
      touchPoints: [CGPoint(x: 200, y: 400), CGPoint(x: 220, y: 440)],
      translation: .zero,
      trailingEdgeX: trailingEdgeX
    )
    XCTAssertEqual(nonEdge.result, .notEdgeGesture)
  }

  func testTrackpadNaturalScrollingDirectionToggle() {
    var sm = TrackpadGestureStateMachine()
    let viewport = CGSize(width: 400, height: 800)

    sm.isNaturalScrolling = true
    _ = sm.handleScroll(phase: .began, translation: .zero, velocity: .zero, viewportSize: viewport)
    let naturalChanged = sm.handleScroll(
      phase: .changed,
      translation: CGPoint(x: 0, y: 80),
      velocity: .zero,
      viewportSize: viewport
    )
    XCTAssertEqual(naturalChanged, [.scroll(x: 0.5, y: 0.5, dx: 0, dy: 0.1, phase: .changed)])
    let naturalEnded = sm.handleScroll(
      phase: .ended,
      translation: CGPoint(x: 0, y: 80),
      velocity: CGPoint(x: 0, y: 400),
      viewportSize: viewport
    )
    XCTAssertTrue(naturalEnded.contains(.scroll(x: 0.5, y: 0.5, dx: 0, dy: 0.5, phase: .momentumBegan)))

    sm.isNaturalScrolling = false
    _ = sm.handleScroll(phase: .began, translation: .zero, velocity: .zero, viewportSize: viewport)
    let classicChanged = sm.handleScroll(
      phase: .changed,
      translation: CGPoint(x: 0, y: 80),
      velocity: .zero,
      viewportSize: viewport
    )
    XCTAssertEqual(classicChanged, [.scroll(x: 0.5, y: 0.5, dx: 0, dy: -0.1, phase: .changed)])
    let classicEnded = sm.handleScroll(
      phase: .ended,
      translation: CGPoint(x: 0, y: 80),
      velocity: CGPoint(x: 0, y: 400),
      viewportSize: viewport
    )
    XCTAssertTrue(classicEnded.contains(.scroll(x: 0.5, y: 0.5, dx: 0, dy: -0.5, phase: .momentumBegan)))
  }

  @MainActor
  func testSessionCanvasTrackpadRecognizersAndNewGestureHooks() {
    let vc = SessionCanvasViewController()
    vc.loadViewIfNeeded()
    vc.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    vc.view.layoutIfNeeded()

    // Touchscreen disables multi-finger trackpad recognizers and double-tap delay
    vc.interactionMode = .touchscreen
    XCTAssertEqual(vc.twoFingerDoubleTapRecognizerForTesting.interTapFailTimeout, 0, accuracy: 0.001)
    XCTAssertFalse(vc.rotationRecognizerForTesting.isEnabled)
    XCTAssertFalse(vc.fourFingerRecognizerForTesting.isEnabled)
    XCTAssertFalse(vc.touchObserverRecognizerForTesting.isEnabled)

    // Trackpad mode activates all 12-gesture recognizers and natural scrolling
    vc.interactionMode = .trackpad
    XCTAssertEqual(vc.twoFingerDoubleTapRecognizerForTesting.interTapFailTimeout, 0.185, accuracy: 0.001)
    XCTAssertTrue(vc.rotationRecognizerForTesting.isEnabled)
    XCTAssertTrue(vc.fourFingerRecognizerForTesting.isEnabled)
    XCTAssertTrue(vc.touchObserverRecognizerForTesting.isEnabled)

    var magnifyEvents: [(Double, MagnifyPhase)] = []
    var keyCombos: [([UInt32], UInt32)] = []
    var scrollEvents: [(Double, ScrollGesturePhase)] = []
    var hints: [String] = []

    vc.onMagnifyEvent = { _, _, amount, phase in magnifyEvents.append((amount, phase)) }
    vc.onKeyCombo = { mods, sym in keyCombos.append((mods, sym)) }
    vc.onScrollEvent = { _, _, _, dy, phase in scrollEvents.append((dy, phase)) }
    vc.onUnsupportedSystemGestureHint = { hints.append($0) }

    vc.performTrackpadTwoFingerDoubleTapForTesting()
    XCTAssertTrue(magnifyEvents.contains(where: { $0.0 > 0.1 && $0.1 == .changed }))

    vc.performTrackpadRotationForTesting(radians: 0.85)
    XCTAssertTrue(keyCombos.contains(where: { $0.0 == [Keysym.commandLeft] && $0.1 == UInt32(UnicodeScalar("r").value) }))

    let start4 = [CGPoint(x: 140, y: 400), CGPoint(x: 180, y: 400), CGPoint(x: 220, y: 400), CGPoint(x: 260, y: 400)]
    let end4Up = start4.map { CGPoint(x: $0.x, y: $0.y - 60) }
    vc.performTrackpadFourFingerForTesting(startPoints: start4, endPoints: end4Up, timestamp: 10.0)
    XCTAssertTrue(keyCombos.contains(where: { $0.0 == [Keysym.controlLeft] && $0.1 == Keysym.up }))

    let edgeResult = vc.performTrackpadRightEdgeSwipeForTesting(
      startPoints: [CGPoint(x: 376, y: 400), CGPoint(x: 380, y: 440)],
      translation: CGPoint(x: -60, y: 0),
      trailingEdgeX: 386
    )
    XCTAssertEqual(edgeResult, .triggeredNotificationCenter)
    XCTAssertEqual(hints.count, 1)

    vc.isNaturalScrollingEnabled = false
    vc.performTrackpadScrollForTesting(deltaY: 60)
    XCTAssertTrue(scrollEvents.contains(where: { $0.0 < 0 && $0.1 == .changed }))
  }

  // MARK: - macOS Curve, Aspect Circularity & Sensitivity Tests

  func testTrackpadMacOSCurvePrecisionSlowMoveAndCrossScreenFlick() {
    // 1. Monotonicity, C1 smoothness (no abrupt step jumps), precision plateau & high-speed cap
    var prevGain = TrackpadGestureStateMachine.macOSCurveGain(forSpeed: 0)
    XCTAssertEqual(prevGain, 1.15, accuracy: 0.0001)
    XCTAssertEqual(TrackpadGestureStateMachine.macOSCurveGain(forSpeed: 80), 1.15, accuracy: 0.0001)
    for speed in stride(from: 10.0, through: 2000.0, by: 10.0) {
      let gain = TrackpadGestureStateMachine.macOSCurveGain(forSpeed: speed)
      XCTAssertGreaterThanOrEqual(gain, prevGain - 1e-12, "Gain must be non-decreasing at \(speed) pt/s")
      XCTAssertLessThan(gain - prevGain, 0.06, "No abrupt step jump between \(speed - 10) and \(speed) pt/s")
      prevGain = gain
    }
    XCTAssertEqual(TrackpadGestureStateMachine.macOSCurveGain(forSpeed: 1600), 4.75, accuracy: 0.0001)
    XCTAssertEqual(TrackpadGestureStateMachine.macOSCurveGain(forSpeed: 3000), 4.75, accuracy: 0.0001)

    // 2. 10 mm (63 pt) slow move at 60 pt/s on 16:9 stays in 4.0%..5.5% screen width across 1080p/1440p/4K
    var sm = TrackpadGestureStateMachine()
    let mat = CGSize(width: 402, height: 226.125)
    let aspect16x9 = 16.0 / 9.0
    _ = sm.handleRelativeMove(phase: .began, deltaView: .zero, velocityView: .zero, viewportSize: mat, displayAspectRatio: aspect16x9)
    _ = sm.handleRelativeMove(
      phase: .changed,
      deltaView: CGPoint(x: 63, y: 0),
      velocityView: CGPoint(x: 60, y: 0),
      viewportSize: mat,
      displayAspectRatio: aspect16x9
    )
    _ = sm.handleRelativeMove(phase: .ended, deltaView: .zero, velocityView: .zero, viewportSize: mat, displayAspectRatio: aspect16x9)

    let normalizedTravel = sm.targetCursor.x - 0.5
    XCTAssertGreaterThanOrEqual(normalizedTravel, 0.04)
    XCTAssertLessThanOrEqual(normalizedTravel, 0.055)
    let px1080 = normalizedTravel * 1920.0
    let px1440 = normalizedTravel * 2560.0
    let px4k = normalizedTravel * 3840.0
    XCTAssertEqual(px1080, 86.94, accuracy: 3.0)
    XCTAssertEqual(px1440, 115.92, accuracy: 4.0)
    XCTAssertEqual(px4k, 173.88, accuracy: 6.0)

    // 3. Fast cross-screen flick (60 mm = 378 pt at 1200 pt/s across 16:9 from x=0) crosses >= 95% of display
    var flickSM = TrackpadGestureStateMachine()
    flickSM.syncCursorPosition(CGPoint(x: 0.0, y: 0.5))
    _ = flickSM.handleRelativeMove(phase: .began, deltaView: .zero, velocityView: .zero, viewportSize: mat, displayAspectRatio: aspect16x9)
    for _ in 0..<10 {
      _ = flickSM.handleRelativeMove(
        phase: .changed,
        deltaView: CGPoint(x: 37.8, y: 0),
        velocityView: CGPoint(x: 1200, y: 0),
        viewportSize: mat,
        displayAspectRatio: aspect16x9
      )
    }
    _ = flickSM.handleRelativeMove(phase: .ended, deltaView: .zero, velocityView: .zero, viewportSize: mat, displayAspectRatio: aspect16x9)
    XCTAssertGreaterThanOrEqual(flickSM.targetCursor.x, 0.95)

    // 4. Velocity EMA damps single-frame velocity spike while preserving zero position lag
    var spikeSM = TrackpadGestureStateMachine()
    _ = spikeSM.handleRelativeMove(phase: .began, deltaView: .zero, velocityView: .zero, viewportSize: mat, displayAspectRatio: aspect16x9)
    _ = spikeSM.handleRelativeMove(phase: .changed, deltaView: CGPoint(x: 5, y: 0), velocityView: CGPoint(x: 60, y: 0), viewportSize: mat, displayAspectRatio: aspect16x9)
    let speedBeforeSpike = spikeSM.currentFilteredSpeed
    _ = spikeSM.handleRelativeMove(phase: .changed, deltaView: CGPoint(x: 5, y: 0), velocityView: CGPoint(x: 1400, y: 0), viewportSize: mat, displayAspectRatio: aspect16x9)
    let speedAtSpike = spikeSM.currentFilteredSpeed
    XCTAssertGreaterThan(speedAtSpike, speedBeforeSpike)
    XCTAssertLessThan(speedAtSpike, 600.0)
    XCTAssertEqual(spikeSM.smoothedCursor, spikeSM.targetCursor)
  }

  func testTrackpadIsotropicCircleOn16x9ExternalDisplayAndOrientationInvariance() {
    let extWidth = 2560.0
    let extHeight = 1440.0
    let aspect = extWidth / extHeight
    let portraitMat = CGSize(width: 402, height: 874)
    let landscapeMat = CGSize(width: 874, height: 402)

    func traceSlowCircle(viewport: CGSize) -> (points: [CGPoint], endCursor: CGPoint) {
      var sm = TrackpadGestureStateMachine()
      let radiusPt = 31.5 // 10 mm diameter = 63 pt
      let steps = 72
      let slowSpeedPtPerSec = 70.0
      var recorded: [CGPoint] = []
      var prevX = radiusPt
      var prevY = 0.0

      _ = sm.handleRelativeMove(phase: .began, deltaView: .zero, velocityView: .zero, viewportSize: viewport, displayAspectRatio: aspect)
      for i in 1...steps {
        let theta = (Double(i) / Double(steps)) * (2.0 * .pi)
        let x = radiusPt * cos(theta)
        let y = radiusPt * sin(theta)
        let dx = x - prevX
        let dy = y - prevY
        prevX = x
        prevY = y
        let angle = atan2(dy, dx)
        let vx = slowSpeedPtPerSec * cos(angle)
        let vy = slowSpeedPtPerSec * sin(angle)
        _ = sm.handleRelativeMove(
          phase: .changed,
          deltaView: CGPoint(x: dx, y: dy),
          velocityView: CGPoint(x: vx, y: vy),
          viewportSize: viewport,
          displayAspectRatio: aspect
        )
        recorded.append(sm.smoothedCursor)
      }
      _ = sm.handleRelativeMove(phase: .ended, deltaView: .zero, velocityView: .zero, viewportSize: viewport, displayAspectRatio: aspect)
      return (recorded, sm.smoothedCursor)
    }

    let portraitResult = traceSlowCircle(viewport: portraitMat)
    let landscapeResult = traceSlowCircle(viewport: landscapeMat)

    let xs = portraitResult.points.map { Double($0.x) * extWidth }
    let ys = portraitResult.points.map { Double($0.y) * extHeight }
    let diameterXPx = (xs.max() ?? 0) - (xs.min() ?? 0)
    let diameterYPx = (ys.max() ?? 0) - (ys.min() ?? 0)

    // Physical pixel circle aspect ratio error must stay well below 1%
    XCTAssertGreaterThan(diameterXPx, 80.0)
    XCTAssertLessThan(diameterXPx, 160.0)
    XCTAssertLessThan(abs(diameterXPx / diameterYPx - 1.0), 0.01)

    // Closed loop returns cleanly to start (0.5, 0.5) with zero lag
    XCTAssertEqual(Double(portraitResult.endCursor.x), 0.5, accuracy: 0.001)
    XCTAssertEqual(Double(portraitResult.endCursor.y), 0.5, accuracy: 0.001)

    // Rotating iPhone between portrait and landscape produces identical cursor trajectory
    for (pPt, lPt) in zip(portraitResult.points, landscapeResult.points) {
      XCTAssertEqual(Double(pPt.x), Double(lPt.x), accuracy: 1e-6)
      XCTAssertEqual(Double(pPt.y), Double(lPt.y), accuracy: 1e-6)
    }
  }

  @MainActor
  func testTrackpadSensitivityLinearScalingAndPersistence() throws {
    let mat = CGSize(width: 402, height: 874)
    let aspect = 16.0 / 9.0

    for speed in [CGFloat(60), CGFloat(350), CGFloat(1200)] {
      var smLow = TrackpadGestureStateMachine()
      smLow.pointerSensitivity = 0.4
      var smDefault = TrackpadGestureStateMachine()
      smDefault.pointerSensitivity = 1.0
      var smHigh = TrackpadGestureStateMachine()
      smHigh.pointerSensitivity = 2.0

      XCTAssertEqual(smLow.effectiveMultiplier(forSpeed: speed) / smDefault.effectiveMultiplier(forSpeed: speed), 0.4, accuracy: 0.0001)
      XCTAssertEqual(smHigh.effectiveMultiplier(forSpeed: speed) / smDefault.effectiveMultiplier(forSpeed: speed), 2.0, accuracy: 0.0001)

      let delta = CGPoint(x: 32, y: -18)
      let velocity = CGPoint(x: speed, y: 0)
      _ = smLow.handleRelativeMove(phase: .changed, deltaView: delta, velocityView: velocity, viewportSize: mat, displayAspectRatio: aspect)
      _ = smDefault.handleRelativeMove(phase: .changed, deltaView: delta, velocityView: velocity, viewportSize: mat, displayAspectRatio: aspect)
      _ = smHigh.handleRelativeMove(phase: .changed, deltaView: delta, velocityView: velocity, viewportSize: mat, displayAspectRatio: aspect)

      let dxDefault = smDefault.targetCursor.x - 0.5
      let dyDefault = smDefault.targetCursor.y - 0.5
      XCTAssertEqual((smLow.targetCursor.x - 0.5) / dxDefault, 0.4, accuracy: 0.0001)
      XCTAssertEqual((smLow.targetCursor.y - 0.5) / dyDefault, 0.4, accuracy: 0.0001)
      XCTAssertEqual((smHigh.targetCursor.x - 0.5) / dxDefault, 2.0, accuracy: 0.0001)
      XCTAssertEqual((smHigh.targetCursor.y - 0.5) / dyDefault, 2.0, accuracy: 0.0001)
    }

    // AppSettings persistence, clamping & label formatting
    let suiteName = "com.veil.client.tests.sensitivity.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defaults.removePersistentDomain(forName: suiteName)
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let settings = AppSettings(defaults: defaults)
    XCTAssertEqual(settings.trackpadSensitivity, 1.0, accuracy: 0.0001)
    XCTAssertEqual(AppSettings.trackpadSensitivityLabel(for: 0.5), "0.5x 精细")
    XCTAssertEqual(AppSettings.trackpadSensitivityLabel(for: 1.0), "1.0x（Mac 默认）")
    XCTAssertEqual(AppSettings.trackpadSensitivityLabel(for: 1.6), "1.6x 快速")

    settings.trackpadSensitivity = 0.1
    XCTAssertEqual(settings.trackpadSensitivity, 0.4, accuracy: 0.0001)
    settings.trackpadSensitivity = 5.0
    XCTAssertEqual(settings.trackpadSensitivity, 2.0, accuracy: 0.0001)
    settings.trackpadSensitivity = 1.45

    let reloaded = AppSettings(defaults: defaults)
    XCTAssertEqual(reloaded.trackpadSensitivity, 1.45, accuracy: 0.0001)
  }

  @MainActor
  func testTrackpadOneFingerLongPressAndThreeFingerDragShareIdenticalCurveAndLiveSensitivity() {
    let viewport = CGSize(width: 402, height: 874)
    let aspect = 16.0 / 9.0
    let delta = CGPoint(x: 42, y: -24)
    let velocity = CGPoint(x: 360, y: -180)

    var moveSM = TrackpadGestureStateMachine()
    var longPressSM = TrackpadGestureStateMachine()
    var threeFingerSM = TrackpadGestureStateMachine()

    _ = moveSM.handleRelativeMove(phase: .began, deltaView: .zero, velocityView: .zero, viewportSize: viewport, displayAspectRatio: aspect)
    _ = moveSM.handleRelativeMove(phase: .changed, deltaView: delta, velocityView: velocity, viewportSize: viewport, displayAspectRatio: aspect)

    _ = longPressSM.handleLongPressDrag(phase: .began, deltaView: .zero, velocityView: .zero, viewportSize: viewport, displayAspectRatio: aspect)
    _ = longPressSM.handleLongPressDrag(phase: .changed, deltaView: delta, velocityView: velocity, viewportSize: viewport, displayAspectRatio: aspect)

    _ = threeFingerSM.handleThreeFingerDrag(phase: .began, deltaView: .zero, velocityView: .zero, viewportSize: viewport, displayAspectRatio: aspect)
    _ = threeFingerSM.handleThreeFingerDrag(phase: .changed, deltaView: delta, velocityView: velocity, viewportSize: viewport, displayAspectRatio: aspect)

    XCTAssertEqual(longPressSM.smoothedCursor.x, moveSM.smoothedCursor.x, accuracy: 1e-12)
    XCTAssertEqual(longPressSM.smoothedCursor.y, moveSM.smoothedCursor.y, accuracy: 1e-12)
    XCTAssertEqual(threeFingerSM.smoothedCursor.x, moveSM.smoothedCursor.x, accuracy: 1e-12)
    XCTAssertEqual(threeFingerSM.smoothedCursor.y, moveSM.smoothedCursor.y, accuracy: 1e-12)

    // Live sensitivity change on an active SessionCanvasViewController routed to external display takes effect immediately
    let coordinator = ExternalDisplayCoordinator(observeSystemNotifications: false)
    let rootVC = ExternalDisplayRootViewController()
    rootVC.view.frame = CGRect(x: 0, y: 0, width: 2560, height: 1440)
    rootVC.loadViewIfNeeded()
    rootVC.view.layoutIfNeeded()

    let vc = SessionCanvasViewController()
    vc.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    vc.loadViewIfNeeded()
    vc.view.layoutIfNeeded()
    vc.interactionMode = .trackpad

    coordinator.simulateExternalDisplayConnectedForTesting(
      rootVC: rootVC,
      pixelSize: DisplaySize(width: 2560, height: 1440)
    )
    coordinator.bindSession(canvas: vc, isStreamingAndUnlocked: true, builtInScaleMode: .aspectFill)

    vc.trackpadSensitivity = 1.0
    vc.performTrackpadMoveForTesting(deltaView: CGPoint(x: 63, y: 0), velocityView: CGPoint(x: 60, y: 0))
    let defaultDeltaX = vc.trackpadCursorNormalizedForTesting.x - 0.5

    vc.trackpadSensitivity = 0.5
    vc.performTrackpadMoveForTesting(deltaView: CGPoint(x: 63, y: 0), velocityView: CGPoint(x: 60, y: 0))
    let halfDeltaX = vc.trackpadCursorNormalizedForTesting.x - (0.5 + defaultDeltaX)
    XCTAssertEqual(halfDeltaX / defaultDeltaX, 0.5, accuracy: 0.001)

    vc.trackpadSensitivity = 2.0
    vc.performTrackpadMoveForTesting(deltaView: CGPoint(x: -63, y: 0), velocityView: CGPoint(x: -60, y: 0))
    let doubleDeltaX = (0.5 + defaultDeltaX + halfDeltaX) - vc.trackpadCursorNormalizedForTesting.x
    XCTAssertEqual(doubleDeltaX / defaultDeltaX, 2.0, accuracy: 0.001)
  }

  @MainActor
  func testSchemeAZoomRoutingSingleAppVsFullDesktopAndExternalDisplay() {
    let vc = SessionCanvasViewController()
    vc.view.frame = CGRect(x: 0, y: 0, width: 874, height: 402)
    vc.loadViewIfNeeded()
    vc.view.layoutIfNeeded()
    vc.videoView.expectedHostDisplaySize = DisplaySize(width: 2560, height: 1440)
    vc.videoScaleMode = .aspectFit
    vc.interactionMode = .touchscreen

    var magnifyCount = 0
    vc.onMagnifyEvent = { _, _, _, _ in magnifyCount += 1 }

    // 1. Single-app mode forwards native .magnify and keeps local zoom at 1.0x.
    vc.activeDesktopMode = .singleApp
    XCTAssertFalse(vc.isLocalViewportZoomEnabled)
    vc.performTouchPinchRoutingForTesting(scale: 1.4, anchorNormalized: CGPoint(x: 0.5, y: 0.5))
    XCTAssertGreaterThan(magnifyCount, 0)
    XCTAssertEqual(vc.viewportZoomScale, 1.0, accuracy: 0.001)

    // 2. Built-in full-desktop mode drives local zoom with zero .magnify events.
    magnifyCount = 0
    vc.activeDesktopMode = .fullDesktop
    XCTAssertTrue(vc.isLocalViewportZoomEnabled)
    vc.performTouchPinchRoutingForTesting(scale: 2.2, anchorNormalized: CGPoint(x: 0.4, y: 0.5))
    XCTAssertEqual(magnifyCount, 0)
    XCTAssertEqual(vc.viewportZoomScale, 2.2, accuracy: 0.001)
    XCTAssertTrue(vc.twoFingerScrollRecognizerForTesting.isEnabled)

    // 3. External display disables local zoom even when fullDesktop is active.
    let coordinator = ExternalDisplayCoordinator(observeSystemNotifications: false)
    let rootVC = ExternalDisplayRootViewController()
    rootVC.view.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    rootVC.loadViewIfNeeded()
    coordinator.simulateExternalDisplayConnectedForTesting(
      rootVC: rootVC,
      pixelSize: DisplaySize(width: 1920, height: 1080)
    )
    coordinator.bindSession(canvas: vc, isStreamingAndUnlocked: true, builtInScaleMode: .aspectFit)
    XCTAssertFalse(vc.isLocalViewportZoomEnabled)
    XCTAssertEqual(vc.viewportZoomScale, 1.0, accuracy: 0.001)
    vc.performTouchPinchRoutingForTesting(scale: 1.3, anchorNormalized: CGPoint(x: 0.5, y: 0.5))
    XCTAssertGreaterThan(magnifyCount, 0)
    coordinator.detachSession(canvas: vc)

    // 4. Switching back to singleApp resets zoom cleanly.
    vc.activeDesktopMode = .fullDesktop
    vc.performTouchPinchRoutingForTesting(scale: 2.0, anchorNormalized: CGPoint(x: 0.5, y: 0.5))
    XCTAssertTrue(vc.isLocalViewportZoomed)
    vc.activeDesktopMode = .singleApp
    XCTAssertFalse(vc.isLocalViewportZoomed)
    XCTAssertEqual(vc.viewportZoomScale, 1.0, accuracy: 0.001)
    XCTAssertEqual(vc.viewportZoomTranslation, .zero)
  }

  @MainActor
  func testZoomedPhysicalThresholdsTrackpadGuardsAndAutoResets() {
    let vc = SessionCanvasViewController()
    vc.view.frame = CGRect(x: 0, y: 0, width: 874, height: 402)
    vc.loadViewIfNeeded()
    vc.view.layoutIfNeeded()
    vc.videoView.expectedHostDisplaySize = DisplaySize(width: 2560, height: 1440)
    vc.videoScaleMode = .aspectFit
    vc.activeDesktopMode = .fullDesktop
    vc.interactionMode = .touchscreen

    // Zoom to 3.0x and pan all the way to the right edge so videoRect.maxX == videoContainerView.frame.maxX.
    let center = CGPoint(x: vc.videoContainerView.frame.midX, y: vc.videoContainerView.frame.midY)
    vc.performLocalViewportPinchForTesting(scaleRatio: 3.0, fromMidpoint: center, toMidpoint: center)
    vc.performLocalViewportPanForTesting(delta: CGPoint(x: -5000, y: 0))
    let activeRect = vc.currentViewportCoordinateMapper().activeVideoRect()
    XCTAssertEqual(activeRect.maxX, vc.videoContainerView.frame.maxX, accuracy: 0.5)

    // 30pt inside the right edge MUST NOT trigger 18pt edge-resize snapping at 3.0x zoom.
    var dragStartNormalized: CGPoint?
    vc.onPointerEvent = { x, y, buttons in
      if buttons.contains(.left) && dragStartNormalized == nil {
        dragStartNormalized = CGPoint(x: x, y: y)
      }
    }
    vc.simulateDragAtViewPointsForTesting(
      from: CGPoint(x: activeRect.maxX - 30, y: vc.videoContainerView.frame.midY),
      to: CGPoint(x: activeRect.maxX - 80, y: vc.videoContainerView.frame.midY)
    )
    if let start = dragStartNormalized {
      XCTAssertLessThan(start.x, 0.995, "30pt from edge at 3.0x zoom must not snap to edge resize")
    } else {
      XCTFail("Expected drag start pointer event")
    }

    // 12pt physical drag after long-press MUST transition to drag (not right-click) even at 3.0x zoom.
    var sawRightClick = false
    var sawLeftDrag = false
    vc.onPointerEvent = { _, _, buttons in
      if buttons.contains(.right) { sawRightClick = true }
      if buttons.contains(.left) { sawLeftDrag = true }
    }
    let pressOrigin = CGPoint(x: vc.videoContainerView.frame.midX, y: vc.videoContainerView.frame.midY)
    vc.simulateLongPressDragAtViewPointsForTesting(
      from: pressOrigin,
      to: CGPoint(x: pressOrigin.x + 12, y: pressOrigin.y)
    )
    XCTAssertTrue(sawLeftDrag)
    XCTAssertFalse(sawRightClick)

    // Trackpad mode in fullDesktop suppresses rotation and two-finger double-tap Smart Zoom,
    // keeps two-finger scroll enabled, and auto-follows cursor near the 14% edge band.
    vc.interactionMode = .trackpad
    XCTAssertFalse(vc.rotationRecognizerForTesting.isEnabled)
    XCTAssertEqual(vc.twoFingerDoubleTapRecognizerForTesting.interTapFailTimeout, 0, accuracy: 0.001)
    XCTAssertTrue(vc.twoFingerScrollRecognizerForTesting.isEnabled)
    let panBeforeFollow = vc.viewportZoomTranslation.x
    vc.performTrackpadMoveForTesting(deltaView: CGPoint(x: 180, y: 0), velocityView: CGPoint(x: 900, y: 0))
    vc.performTrackpadMoveForTesting(deltaView: CGPoint(x: -420, y: 0), velocityView: CGPoint(x: -1100, y: 0))
    XCTAssertNotEqual(vc.viewportZoomTranslation.x, panBeforeFollow)

    // Switching back to singleApp restores rotation and Smart Zoom timeout.
    vc.activeDesktopMode = .singleApp
    XCTAssertTrue(vc.rotationRecognizerForTesting.isEnabled)
    XCTAssertEqual(vc.twoFingerDoubleTapRecognizerForTesting.interTapFailTimeout, 0.185, accuracy: 0.001)

    // Display mode commit auto-resets zoom cleanly in fullDesktop.
    vc.activeDesktopMode = .fullDesktop
    vc.performLocalViewportPinchForTesting(scaleRatio: 2.0, fromMidpoint: center, toMidpoint: center)
    XCTAssertTrue(vc.isLocalViewportZoomed)
    vc.applyDesktopModeDisplayChange(mode: .fullDesktop, displaySize: DisplaySize(width: 1920, height: 1080))
    XCTAssertFalse(vc.isLocalViewportZoomed)
    XCTAssertEqual(vc.viewportZoomScale, 1.0, accuracy: 0.001)
  }
}
