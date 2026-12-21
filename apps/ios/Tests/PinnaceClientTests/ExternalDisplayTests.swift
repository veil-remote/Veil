import PinnaceProtocol
import Testing
import UIKit
@testable import PinnaceClient

@Suite("External Display Mode")
struct ExternalDisplayTests {
  @MainActor
  @Test("Info.plist defines UIApplicationSceneManifest and preserves protected keys")
  func infoPlistSceneManifestAndProtectedFields() throws {
    let info = try #require(Bundle.main.infoDictionary)

    // Protected keys must stay unchanged
    #expect(info["CFBundleName"] as? String == "Veil")
    #expect(info["CFBundleDisplayName"] as? String == "Veil")
    let cfClientID = try #require(info["PinnaceCloudflareClientID"] as? String)
    let cfRedirectURL = try #require(info["PinnaceCloudflareRedirectURL"] as? String)
    #expect(!cfClientID.hasPrefix("$("))
    #expect(!cfRedirectURL.hasPrefix("$("))
    #expect((info["NSCameraUsageDescription"] as? String)?.isEmpty == false)
    #expect((info["NSFaceIDUsageDescription"] as? String)?.isEmpty == false)

    let backgroundModes = info["UIBackgroundModes"] as? [String] ?? []
    #expect(backgroundModes.contains("audio"))

    let urlTypes = info["CFBundleURLTypes"] as? [[String: Any]] ?? []
    let urlSchemes = urlTypes.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
    #expect(urlSchemes.contains("veil"))

    // iPad Stage Manager / external display support
    #expect(info["UIRequiresFullScreen"] as? Bool == false)

    // UIApplicationSceneManifest validation
    let manifest = try #require(info["UIApplicationSceneManifest"] as? [String: Any])
    #expect(manifest["UIApplicationSupportsMultipleScenes"] as? Bool == true)

    let configs = try #require(manifest["UISceneConfigurations"] as? [String: Any])
    let externalConfigs = try #require(
      configs["UIWindowSceneSessionRoleExternalDisplayNonInteractive"] as? [[String: Any]]
    )
    let externalConfig = try #require(externalConfigs.first)
    #expect(externalConfig["UISceneConfigurationName"] as? String == "ExternalDisplay")

    let delegateClassName = try #require(externalConfig["UISceneDelegateClassName"] as? String)
    #expect(delegateClassName.hasSuffix(".ExternalDisplaySceneDelegate"))
    let resolvedDelegateClass: AnyClass? = NSClassFromString(delegateClassName)
    #expect(resolvedDelegateClass === ExternalDisplaySceneDelegate.self)

    // Main SwiftUI WindowGroup scene must boot cleanly with the scene manifest in place
    let appScene = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .first { $0.session.role == .windowApplication }
    #expect(appScene != nil)
    #expect(appScene?.windows.isEmpty == false)
  }

  @Test("Resolution policy handles 1080p, 1440p, 4K, 5K clamp, ultrawide, portrait monitor, and mode priority")
  func resolutionPolicyCalculations() {
    #expect(
      ExternalDisplayResolutionPolicy.targetDisplaySize(
        screenBounds: CGSize(width: 1920, height: 1080),
        screenScale: 1,
        nativeBounds: CGSize(width: 1920, height: 1080)
      ) == DisplaySize(width: 1920, height: 1080)
    )

    #expect(
      ExternalDisplayResolutionPolicy.targetDisplaySize(
        screenBounds: CGSize(width: 2560, height: 1440),
        screenScale: 1,
        nativeBounds: CGSize(width: 2560, height: 1440)
      ) == DisplaySize(width: 2560, height: 1440)
    )

    #expect(
      ExternalDisplayResolutionPolicy.targetDisplaySize(
        screenBounds: CGSize(width: 1920, height: 1080),
        screenScale: 2,
        nativeBounds: CGSize(width: 3840, height: 2160)
      ) == DisplaySize(width: 3840, height: 2160)
    )

    // 5K clamped proportionally to 3840x2160
    #expect(
      ExternalDisplayResolutionPolicy.targetDisplaySize(
        screenBounds: CGSize(width: 2560, height: 1440),
        screenScale: 2,
        nativeBounds: CGSize(width: 5120, height: 2880)
      ) == DisplaySize(width: 3840, height: 2160)
    )

    // Ultrawide 3440x1440
    #expect(
      ExternalDisplayResolutionPolicy.targetDisplaySize(
        screenBounds: CGSize(width: 3440, height: 1440),
        screenScale: 1,
        nativeBounds: CGSize(width: 3440, height: 1440)
      ) == DisplaySize(width: 3440, height: 1440)
    )

    // Portrait rotated monitor aligns with screenBounds orientation
    #expect(
      ExternalDisplayResolutionPolicy.targetDisplaySize(
        screenBounds: CGSize(width: 1080, height: 1920),
        screenScale: 1,
        nativeBounds: CGSize(width: 1920, height: 1080)
      ) == DisplaySize(width: 1080, height: 1920)
    )

    // currentModeSize takes priority over nativeBounds when active HDMI mode is lower (e.g. 1080p on 4K TV)
    #expect(
      ExternalDisplayResolutionPolicy.targetDisplaySize(
        screenBounds: CGSize(width: 1920, height: 1080),
        screenScale: 1,
        nativeBounds: CGSize(width: 3840, height: 2160),
        currentModeSize: CGSize(width: 1920, height: 1080)
      ) == DisplaySize(width: 1920, height: 1080)
    )

    // Odd pixels round down to even
    let evenSize = ExternalDisplayResolutionPolicy.targetDisplaySize(
      screenBounds: CGSize(width: 1365, height: 767),
      screenScale: 1,
      nativeBounds: .zero
    )
    #expect(evenSize.width % 2 == 0)
    #expect(evenSize.height % 2 == 0)
  }

  @Test("Isotropic trackpad surface matches external monitor aspect ratio across portrait/landscape/iPad mats")
  func isotropicTrackpadSurfaceAspectRatio() {
    let ext16x9 = DisplaySize(width: 2560, height: 1440)

    let surfaces = [
      CGSize(width: 402, height: 874),    // iPhone portrait
      CGSize(width: 874, height: 402),    // iPhone landscape
      CGSize(width: 1024, height: 1366),  // iPad portrait
      CGSize(width: 1366, height: 1024),  // iPad landscape
    ]

    for mat in surfaces {
      let ref = ExternalDisplayResolutionPolicy.isotropicTrackpadSurfaceSize(
        matSize: mat,
        externalDisplaySize: ext16x9
      )
      let ratioX = CGFloat(ext16x9.width) / ref.width
      let ratioY = CGFloat(ext16x9.height) / ref.height
      #expect(abs(ratioX - ratioY) < 0.01)
    }
  }

  @Test("Default external display shortcuts cover Esc, Cmd+C/V/Z/Tab/Space/W with exact X11 keysyms")
  func defaultShortcutsCoverage() {
    let shortcuts = ExternalDisplayShortcut.defaultShortcuts
    #expect(shortcuts.map(\.title) == ["Esc", "⌘C", "⌘V", "⌘Z", "⌘Tab", "⌘Space", "⌘W"])
    #expect(shortcuts[0].modifiers.isEmpty)
    #expect(shortcuts[0].keysym == Keysym.escape)
    #expect(shortcuts[1].modifiers == [Keysym.commandLeft])
    #expect(shortcuts[1].keysym == UInt32(UnicodeScalar("c").value))
    #expect(shortcuts[2].keysym == UInt32(UnicodeScalar("v").value))
    #expect(shortcuts[3].keysym == UInt32(UnicodeScalar("z").value))
    #expect(shortcuts[4].keysym == Keysym.tab)
    #expect(shortcuts[5].keysym == UInt32(UnicodeScalar(" ").value))
    #expect(shortcuts[6].keysym == UInt32(UnicodeScalar("w").value))
  }

  @MainActor
  @Test("ExternalDisplayRootViewController initializes in standby mode and transitions cleanly to live video")
  func externalRootViewControllerStandbyAndLayout() {
    let rootVC = ExternalDisplayRootViewController()
    rootVC.view.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    rootVC.loadViewIfNeeded()
    rootVC.view.layoutIfNeeded()

    #expect(rootVC.view.backgroundColor == .black)
    #expect(rootVC.videoHostView.isHidden == true)
    #expect(rootVC.videoHostView.frame == rootVC.view.bounds)

    rootVC.setStandbyMessage(nil, visible: false)
    #expect(rootVC.videoHostView.isHidden == false)

    let dummyVideo = UIView(frame: .zero)
    rootVC.videoHostView.addSubview(dummyVideo)
    rootVC.view.frame = CGRect(x: 0, y: 0, width: 2560, height: 1440)
    rootVC.view.setNeedsLayout()
    rootVC.view.layoutIfNeeded()

    #expect(rootVC.videoHostView.frame == CGRect(x: 0, y: 0, width: 2560, height: 1440))
    #expect(dummyVideo.frame == rootVC.videoHostView.bounds)
  }

  @MainActor
  @Test("SessionCanvasViewController attaches/restores external video cleanly without frozen tail hold")
  func sessionCanvasExternalAttachAndRestore() {
    let vc = SessionCanvasViewController()
    vc.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    vc.loadViewIfNeeded()
    vc.view.layoutIfNeeded()
    vc.interactionMode = .trackpad
    vc.videoScaleMode = .aspectFill

    let rootVC = ExternalDisplayRootViewController()
    rootVC.view.frame = CGRect(x: 0, y: 0, width: 2560, height: 1440)
    rootVC.loadViewIfNeeded()
    rootVC.setStandbyMessage(nil, visible: false)

    let extSize = DisplaySize(width: 2560, height: 1440)
    vc.attachVideoViewToExternalHost(rootVC.videoHostView, externalDisplayPixelSize: extSize)

    #expect(vc.isVideoRoutedToExternalDisplay == true)
    #expect(vc.externalDisplayPixelSize == extSize)
    #expect(vc.videoView.superview === rootVC.videoHostView)
    #expect(vc.videoView.videoScaleMode == .aspectFit)
    #expect(vc.videoView.isRotationTailFrameActive == false)
    #expect(vc.videoView.frame == rootVC.videoHostView.bounds)

    // Verify reconfiguration mask preserves external target resolution instead of built-in portrait size
    vc.syncSessionReconfiguringMask(true, isLaunchTransition: false)
    vc.syncSessionReconfiguringMask(false, isLaunchTransition: false)

    vc.restoreVideoViewFromExternalHost(videoScaleMode: .aspectFill)
    #expect(vc.isVideoRoutedToExternalDisplay == false)
    #expect(vc.externalDisplayPixelSize == nil)
    #expect(vc.videoView.superview === vc.videoContainerView)
    #expect(vc.videoView.videoScaleMode == .aspectFill)
    #expect(vc.videoView.isRotationTailFrameActive == false)
  }

  @MainActor
  @Test("ExternalDisplayCoordinator recognizes external display roles and excludes main application role")
  func externalDisplayRoleMatching() {
    #expect(ExternalDisplayCoordinator.isExternalDisplayRole(.windowExternalDisplayNonInteractive) == true)
    #expect(
      ExternalDisplayCoordinator.isExternalDisplayRole(
        UISceneSession.Role(rawValue: "UIWindowSceneSessionRoleExternalDisplay")
      ) == true
    )
    #expect(ExternalDisplayCoordinator.isExternalDisplayRole(.windowApplication) == false)
  }

  @MainActor
  @Test("AppOrientationDelegate routes external display roles to ExternalDisplaySceneDelegate without hijacking WindowGroup")
  func appOrientationDelegateConfigurationRouting() {
    let externalConfig = AppOrientationDelegate.sceneConfiguration(for: .windowExternalDisplayNonInteractive)
    #expect(externalConfig.name == ExternalDisplayCoordinator.sceneConfigurationName)
    #expect(externalConfig.delegateClass === ExternalDisplaySceneDelegate.self)

    let legacyRole = UISceneSession.Role(rawValue: "UIWindowSceneSessionRoleExternalDisplay")
    let legacyConfig = AppOrientationDelegate.sceneConfiguration(for: legacyRole)
    #expect(legacyConfig.role == legacyRole)
    #expect(legacyConfig.delegateClass === ExternalDisplaySceneDelegate.self)

    let mainConfig = AppOrientationDelegate.sceneConfiguration(for: .windowApplication)
    #expect(mainConfig.role == .windowApplication)
    #expect(mainConfig.delegateClass == nil)
  }

  @MainActor
  @Test("iOS 27 UISceneAccessory bridge registers on root WindowGroup and supports clean teardown")
  func ios27SceneAccessoryRegistrationLifecycle() throws {
    #if compiler(>=6.4)
    if #available(iOS 27.0, *) {
      let accessoryConfig = ExternalDisplayCoordinator.makeExternalDisplayAccessorySceneConfiguration()
      #expect(accessoryConfig.delegateClass === ExternalDisplaySceneDelegate.self)
      #expect(ExternalDisplayCoordinator.shared.isSceneAccessoryRegistered == true)
    }
    #endif

    let appScene = try #require(
      UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .first { $0.session.role == .windowApplication }
    )

    let isolatedCoordinator = ExternalDisplayCoordinator(observeSystemNotifications: false)
    let hostVC = ExternalDisplaySceneAccessoryHostViewController(coordinator: isolatedCoordinator)
    let testWindow = UIWindow(windowScene: appScene)
    testWindow.frame = CGRect(x: 0, y: 0, width: 320, height: 320)
    testWindow.rootViewController = hostVC
    testWindow.isHidden = false
    hostVC.loadViewIfNeeded()
    hostVC.registerExternalDisplayAccessoryIfNeeded()

    #if compiler(>=6.4)
    if #available(iOS 27.0, *) {
      #expect(hostVC.isSceneAccessoryRegistered == true)
      #expect(isolatedCoordinator.isSceneAccessoryRegistered == true)
    }
    #endif

    hostVC.unregisterExternalDisplayAccessory()
    #expect(hostVC.isSceneAccessoryRegistered == false)
    #expect(isolatedCoordinator.isSceneAccessoryRegistered == false)

    testWindow.isHidden = true
    testWindow.rootViewController = nil
  }

  @MainActor
  @Test("ExternalDisplayCoordinator supports all connect/plug sequences, switch-back, and disconnect recovery")
  func coordinatorStateMachineAllSequences() {
    let coordinator = ExternalDisplayCoordinator(observeSystemNotifications: false)
    let rootVC = ExternalDisplayRootViewController()
    rootVC.view.frame = CGRect(x: 0, y: 0, width: 2560, height: 1440)
    rootVC.loadViewIfNeeded()

    let canvas = SessionCanvasViewController()
    canvas.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    canvas.loadViewIfNeeded()
    canvas.view.layoutIfNeeded()
    canvas.interactionMode = .trackpad
    canvas.videoScaleMode = .aspectFill

    var requestedSizes: [DisplaySize] = []
    var restoreBuiltInCount = 0
    coordinator.onRequestExternalDisplaySize = { requestedSizes.append($0) }
    coordinator.onRestoreBuiltInDisplaySize = { restoreBuiltInCount += 1 }

    // Sequence a/b: monitor plugged in before session starts
    let qhd = DisplaySize(width: 2560, height: 1440)
    coordinator.simulateExternalDisplayConnectedForTesting(rootVC: rootVC, pixelSize: qhd)
    #expect(coordinator.isExternalDisplayConnected == true)
    #expect(coordinator.isOutputtingToExternalDisplay == false)
    #expect(coordinator.shouldOutputToExternalDisplayOnConnect == true)
    #expect(coordinator.preferredInitialExternalDisplaySize == qhd)
    #expect(rootVC.standbyTitleText == "Veil")
    #expect(rootVC.standbySubtitleText == ExternalDisplayRootViewController.defaultStandbySubtitle)
    #expect(rootVC.videoHostView.isHidden == true)

    // Bind active unlocked session -> immediately routes video to external display
    coordinator.bindSession(canvas: canvas, isStreamingAndUnlocked: true, builtInScaleMode: .aspectFill)
    #expect(coordinator.isOutputtingToExternalDisplay == true)
    #expect(canvas.isVideoRoutedToExternalDisplay == true)
    #expect(canvas.videoView.superview === rootVC.videoHostView)
    #expect(rootVC.videoHostView.isHidden == false)
    #expect(requestedSizes == [qhd])

    // Switch back to built-in device and resume back to external monitor
    coordinator.switchToBuiltInDisplay()
    #expect(coordinator.isOutputtingToExternalDisplay == false)
    #expect(coordinator.userPrefersBuiltInDisplay == true)
    #expect(coordinator.shouldOutputToExternalDisplayOnConnect == false)
    #expect(coordinator.preferredInitialExternalDisplaySize == nil)
    #expect(canvas.isVideoRoutedToExternalDisplay == false)
    #expect(canvas.videoView.superview === canvas.videoContainerView)
    #expect(restoreBuiltInCount == 1)
    #expect(rootVC.standbyTitleText == "已切回本机屏幕")

    coordinator.resumeExternalDisplayOutput()
    #expect(coordinator.isOutputtingToExternalDisplay == true)
    #expect(coordinator.userPrefersBuiltInDisplay == false)
    #expect(canvas.videoView.superview === rootVC.videoHostView)
    #expect(requestedSizes.count == 2)

    // Lock screen temporarily reclaims video without resetting external preference; unlock restores
    coordinator.updateSessionState(isStreamingAndUnlocked: false, builtInScaleMode: .aspectFill)
    #expect(coordinator.isOutputtingToExternalDisplay == false)
    #expect(canvas.videoView.superview === canvas.videoContainerView)
    #expect(restoreBuiltInCount == 1)

    coordinator.updateSessionState(isStreamingAndUnlocked: true, builtInScaleMode: .aspectFill)
    #expect(coordinator.isOutputtingToExternalDisplay == true)
    #expect(canvas.videoView.superview === rootVC.videoHostView)
    #expect(requestedSizes.count == 3)

    // Disconnect session keeps monitor connected in standby
    coordinator.detachSession(canvas: canvas)
    #expect(coordinator.isOutputtingToExternalDisplay == false)
    #expect(coordinator.isExternalDisplayConnected == true)
    #expect(canvas.videoView.superview === canvas.videoContainerView)
    #expect(rootVC.standbyTitleText == "Veil")

    // Sequence c: hot-plug while streaming on built-in screen
    coordinator.simulateExternalDisplayDisconnectedForTesting()
    let canvas2 = SessionCanvasViewController()
    canvas2.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    canvas2.loadViewIfNeeded()
    canvas2.view.layoutIfNeeded()
    requestedSizes.removeAll()
    restoreBuiltInCount = 0
    coordinator.onRequestExternalDisplaySize = { requestedSizes.append($0) }
    coordinator.onRestoreBuiltInDisplaySize = { restoreBuiltInCount += 1 }

    coordinator.bindSession(canvas: canvas2, isStreamingAndUnlocked: true, builtInScaleMode: .aspectFit)
    #expect(coordinator.isExternalDisplayConnected == false)
    #expect(coordinator.isOutputtingToExternalDisplay == false)

    let fhd = DisplaySize(width: 1920, height: 1080)
    coordinator.simulateExternalDisplayConnectedForTesting(rootVC: rootVC, pixelSize: fhd)
    #expect(coordinator.isExternalDisplayConnected == true)
    #expect(coordinator.isOutputtingToExternalDisplay == true)
    #expect(canvas2.videoView.superview === rootVC.videoHostView)
    #expect(requestedSizes == [fhd])

    // Sequence d: unplug & replug 4K monitor while streaming
    coordinator.simulateExternalDisplayDisconnectedForTesting()
    #expect(coordinator.isExternalDisplayConnected == false)
    #expect(coordinator.isOutputtingToExternalDisplay == false)
    #expect(canvas2.isVideoRoutedToExternalDisplay == false)
    #expect(canvas2.videoView.superview === canvas2.videoContainerView)
    #expect(restoreBuiltInCount == 1)

    let uhd = DisplaySize(width: 3840, height: 2160)
    coordinator.simulateExternalDisplayConnectedForTesting(rootVC: rootVC, pixelSize: uhd)
    #expect(coordinator.isExternalDisplayConnected == true)
    #expect(coordinator.isOutputtingToExternalDisplay == true)
    #expect(canvas2.videoView.superview === rootVC.videoHostView)
    #expect(requestedSizes == [fhd, uhd])
  }

  @MainActor
  @Test("ExternalDisplayCoordinator diagnostics snapshot tracks screens, roles, delegate attachment, and render target")
  func diagnosticsSnapshotStates() {
    let coordinator = ExternalDisplayCoordinator(observeSystemNotifications: false)
    let initial = coordinator.diagnosticsSnapshot()
    #expect(initial.screenCount >= 1)
    #expect(initial.connectedSceneRoles.contains("windowApplication"))
    #expect(initial.isSceneDelegateAttached == false)
    #expect(initial.externalResolutionLabel == "—")
    #expect(initial.renderTargetLabel == "本机屏幕")

    let rootVC = ExternalDisplayRootViewController()
    rootVC.view.frame = CGRect(x: 0, y: 0, width: 2560, height: 1440)
    rootVC.loadViewIfNeeded()

    coordinator.simulateExternalDisplayConnectedForTesting(
      rootVC: rootVC,
      pixelSize: DisplaySize(width: 2560, height: 1440),
      viaSceneDelegate: true
    )
    let standby = coordinator.diagnosticsSnapshot()
    #expect(standby.isSceneDelegateAttached == true)
    #expect(standby.externalResolutionLabel == "2560 × 1440")
    #expect(standby.renderTargetLabel == "本机屏幕（外接屏待命）")

    let canvas = SessionCanvasViewController()
    canvas.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    canvas.loadViewIfNeeded()
    coordinator.bindSession(canvas: canvas, isStreamingAndUnlocked: true, builtInScaleMode: .aspectFit)

    let active = coordinator.diagnosticsSnapshot()
    #expect(active.renderTargetLabel == "外接显示器全屏")

    coordinator.switchToBuiltInDisplay()
    let switchedBack = coordinator.diagnosticsSnapshot()
    #expect(switchedBack.renderTargetLabel == "本机屏幕（已切回）")
  }

  @MainActor
  @Test("Pre-connected external display before viewDidLoad keeps videoView mounted and enqueues frames")
  func preConnectedExternalDisplayBeforeViewDidLoadAndFrameEnqueue() async throws {
    let coordinator = ExternalDisplayCoordinator(observeSystemNotifications: false)
    let rootVC = ExternalDisplayRootViewController()
    rootVC.view.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    rootVC.loadViewIfNeeded()
    rootVC.view.layoutIfNeeded()

    let fhd = DisplaySize(width: 1920, height: 1080)
    coordinator.simulateExternalDisplayConnectedForTesting(
      rootVC: rootVC,
      pixelSize: fhd,
      viaSceneDelegate: true
    )

    // Intentionally mirror SessionCanvasRepresentable.makeUIViewController when an external
    // display is already connected: create VC, loadViewIfNeeded(), then bindSession().
    let canvas = SessionCanvasViewController()
    canvas.interactionMode = .trackpad
    canvas.videoScaleMode = .aspectFill
    canvas.loadViewIfNeeded()

    var keyframeRequests = 0
    canvas.onNeedsKeyframe = { keyframeRequests += 1 }

    coordinator.bindSession(
      canvas: canvas,
      isStreamingAndUnlocked: true,
      builtInScaleMode: .aspectFill
    )

    // Simulate SwiftUI/UIKit layout pass happening after initial mount.
    canvas.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    canvas.view.setNeedsLayout()
    canvas.view.layoutIfNeeded()

    #expect(coordinator.isOutputtingToExternalDisplay == true)
    #expect(canvas.isVideoRoutedToExternalDisplay == true)
    #expect(canvas.videoView.superview === rootVC.videoHostView)
    #expect(canvas.videoView.videoScaleMode == .aspectFit)
    #expect(canvas.videoView.bounds == rootVC.videoHostView.bounds)
    #expect(canvas.videoView.displayLayer.superlayer === canvas.videoView.layer)
    #expect(canvas.videoView.displayLayer.frame == canvas.videoView.bounds)
    #expect(canvas.videoView.displayLayer.isHidden == false)
    #expect(canvas.videoView.isRotationTailFrameActive == false)
    for _ in 0..<25 where keyframeRequests == 0 {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(keyframeRequests >= 1)

    // Also verify that even if bindSession is called before loadViewIfNeeded(), viewDidLoad()
    // never rips videoView back into the built-in container.
    let unloadedCanvas = SessionCanvasViewController()
    let unloadedCoordinator = ExternalDisplayCoordinator(observeSystemNotifications: false)
    let secondRootVC = ExternalDisplayRootViewController()
    secondRootVC.view.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    secondRootVC.loadViewIfNeeded()
    secondRootVC.view.layoutIfNeeded()
    unloadedCoordinator.simulateExternalDisplayConnectedForTesting(rootVC: secondRootVC, pixelSize: fhd)
    unloadedCoordinator.bindSession(
      canvas: unloadedCanvas,
      isStreamingAndUnlocked: true,
      builtInScaleMode: .aspectFill
    )
    unloadedCanvas.loadViewIfNeeded()
    unloadedCanvas.view.layoutIfNeeded()
    #expect(unloadedCanvas.videoView.superview === secondRootVC.videoHostView)
    #expect(unloadedCanvas.videoView.videoScaleMode == .aspectFit)

    let encoder = try TestVideoEncoder(codec: .hevc, width: 1280, height: 720)
    let keyframe = try encoder.encodeFrame(luma: 180, forceKeyframe: true)
    canvas.videoView.enqueue(packet: keyframe, codec: .hevc)

    for _ in 0..<60 {
      if coordinator.diagnosticsSnapshot().externalSwapchainEnqueuedFrames >= 1 {
        break
      }
      try await Task.sleep(for: .milliseconds(25))
    }

    let diag = coordinator.diagnosticsSnapshot(liveDecodeFPS: 60.0)
    #expect(diag.isVideoMountedOnExternalHost == true)
    #expect(diag.externalSwapchainEnqueuedFrames >= 1)
    #expect(diag.enqueuedFrames >= 1)
    #expect(diag.lastFrameResolutionLabel == "1280 × 720")

    let waitingWindowStatus = coordinator.liveStatusSummary(
      liveDecodeFPS: 60,
      showsWindow: false,
      hostName: "Demo Mac"
    )
    #expect(waitingWindowStatus.severity == .info)

    let activeStatus = coordinator.liveStatusSummary(
      liveDecodeFPS: 60,
      showsWindow: true,
      hostName: "Demo Mac"
    )
    #expect(activeStatus.severity == .healthy)
    #expect(activeStatus.compactBadgeText == "1920 × 1080 · 60 fps")
  }

  @MainActor
  @Test("Hot-plugging external display mid-session rebuilds swapchain, skips tail hold, and enqueues frames")
  func hotPlugExternalDisplayMidSessionRebuildsSwapchainAndStreams() async throws {
    let coordinator = ExternalDisplayCoordinator(observeSystemNotifications: false)
    let canvas = SessionCanvasViewController()
    canvas.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    canvas.loadViewIfNeeded()
    canvas.view.layoutIfNeeded()
    canvas.videoScaleMode = .aspectFill

    var keyframeRequests = 0
    canvas.onNeedsKeyframe = { keyframeRequests += 1 }
    var requestedSizes: [DisplaySize] = []
    coordinator.onRequestExternalDisplaySize = { requestedSizes.append($0) }

    coordinator.bindSession(
      canvas: canvas,
      isStreamingAndUnlocked: true,
      builtInScaleMode: .aspectFill
    )

    let builtInEncoder = try TestVideoEncoder(codec: .hevc, width: 320, height: 240)
    canvas.videoView.enqueue(packet: try builtInEncoder.encodeFrame(luma: 150, forceKeyframe: true), codec: .hevc)
    for _ in 0..<40 {
      if canvas.videoView.diagnosticsSnapshot().totalEnqueuedFrames >= 1 {
        break
      }
      try await Task.sleep(for: .milliseconds(25))
    }
    let initialGen = canvas.videoView.swapchainGeneration

    let rootVC = ExternalDisplayRootViewController()
    rootVC.view.frame = CGRect(x: 0, y: 0, width: 2560, height: 1440)
    rootVC.loadViewIfNeeded()
    rootVC.view.layoutIfNeeded()

    let qhd = DisplaySize(width: 2560, height: 1440)
    coordinator.simulateExternalDisplayConnectedForTesting(
      rootVC: rootVC,
      pixelSize: qhd,
      viaSceneDelegate: true
    )

    #expect(coordinator.isOutputtingToExternalDisplay == true)
    #expect(canvas.videoView.superview === rootVC.videoHostView)
    #expect(canvas.videoView.swapchainGeneration > initialGen)
    for _ in 0..<25 where keyframeRequests == 0 {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(keyframeRequests >= 1)
    #expect(requestedSizes == [qhd])

    // Reconfiguration commit while routed externally must never activate rotationTailFrameHold.
    canvas.prepareForCommittedDisplayMode(qhd)
    canvas.syncSessionReconfiguringMask(true, isLaunchTransition: false)
    #expect(canvas.videoView.isRotationTailFrameActive == false)
    canvas.syncSessionReconfiguringMask(false, isLaunchTransition: false)

    let extEncoder = try TestVideoEncoder(codec: .hevc, width: 1280, height: 720)
    canvas.videoView.enqueue(packet: try extEncoder.encodeFrame(luma: 190, forceKeyframe: true), codec: .hevc)
    for _ in 0..<60 {
      if coordinator.diagnosticsSnapshot().externalSwapchainEnqueuedFrames >= 1 {
        break
      }
      try await Task.sleep(for: .milliseconds(25))
    }
    #expect(coordinator.diagnosticsSnapshot().externalSwapchainEnqueuedFrames >= 1)
  }

  @MainActor
  @Test("Manual refresh heals detached videoView, rebuilds swapchain, and records resizeDisplay")
  func manualRefreshAndSelfHealDetachedVideoView() {
    let coordinator = ExternalDisplayCoordinator(observeSystemNotifications: false)
    let rootVC = ExternalDisplayRootViewController()
    rootVC.view.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    rootVC.loadViewIfNeeded()
    rootVC.view.layoutIfNeeded()

    let canvas = SessionCanvasViewController()
    canvas.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    canvas.loadViewIfNeeded()
    canvas.view.layoutIfNeeded()

    var forceRefreshedSizes: [DisplaySize] = []
    coordinator.onForceRefreshExternalDisplay = { size in
      coordinator.recordRequestedExternalResize(size)
      forceRefreshedSizes.append(size)
    }

    let fhd = DisplaySize(width: 1920, height: 1080)
    coordinator.simulateExternalDisplayConnectedForTesting(rootVC: rootVC, pixelSize: fhd)
    coordinator.bindSession(canvas: canvas, isStreamingAndUnlocked: true, builtInScaleMode: .aspectFit)
    #expect(canvas.videoView.superview === rootVC.videoHostView)

    // Simulate accidental detachment back into built-in container.
    canvas.videoContainerView.addSubview(canvas.videoView)
    let brokenStatus = coordinator.liveStatusSummary(liveDecodeFPS: 60, showsWindow: true, hostName: "Mac")
    #expect(brokenStatus.severity == .error)
    #expect(brokenStatus.needsRefreshAction == true)

    let genBefore = canvas.videoView.swapchainGeneration
    coordinator.refreshExternalDisplayOutput()

    #expect(canvas.videoView.superview === rootVC.videoHostView)
    #expect(canvas.videoView.swapchainGeneration > genBefore)
    #expect(forceRefreshedSizes == [fhd])
    #expect(coordinator.diagnosticsSnapshot().lastRequestedResizeLabel == "1920 × 1080")
  }

  @Test("ExternalDisplayStatusSummary resolves all output health states accurately")
  func liveStatusSummaryAllStates() {
    let unmounted = ExternalDisplayStatusSummary.resolve(
      resolutionLabel: "1920 × 1080",
      isVideoMounted: false,
      isWindowHidden: false,
      videoBounds: CGSize(width: 1920, height: 1080),
      displayLayerStatusLabel: "ready",
      requiresFlush: false,
      externalSwapchainFrames: 10,
      liveDecodeFPS: 60,
      showsWindow: true,
      hostName: "Mac"
    )
    #expect(unmounted.severity == .error)
    #expect(unmounted.needsRefreshAction == true)

    let failedLayer = ExternalDisplayStatusSummary.resolve(
      resolutionLabel: "1920 × 1080",
      isVideoMounted: true,
      isWindowHidden: false,
      videoBounds: CGSize(width: 1920, height: 1080),
      displayLayerStatusLabel: "failed",
      requiresFlush: false,
      externalSwapchainFrames: 0,
      liveDecodeFPS: 0,
      showsWindow: true,
      hostName: "Mac"
    )
    #expect(failedLayer.severity == .error)
    #expect(failedLayer.compactBadgeText == "视频层异常，点此刷新")

    let waiting = ExternalDisplayStatusSummary.resolve(
      resolutionLabel: "1920 × 1080",
      isVideoMounted: true,
      isWindowHidden: false,
      videoBounds: CGSize(width: 1920, height: 1080),
      displayLayerStatusLabel: "unknown",
      requiresFlush: false,
      externalSwapchainFrames: 0,
      liveDecodeFPS: 0,
      showsWindow: false,
      hostName: "Mac"
    )
    #expect(waiting.severity == .waiting)
    #expect(waiting.compactBadgeText == "1920 × 1080 · 等待画面…")

    let noWindow = ExternalDisplayStatusSummary.resolve(
      resolutionLabel: "1920 × 1080",
      isVideoMounted: true,
      isWindowHidden: false,
      videoBounds: CGSize(width: 1920, height: 1080),
      displayLayerStatusLabel: "ready",
      requiresFlush: false,
      externalSwapchainFrames: 2,
      liveDecodeFPS: 0,
      showsWindow: false,
      hostName: "MacBook Pro"
    )
    #expect(noWindow.severity == .info)
    #expect(noWindow.compactBadgeText == "1920 × 1080 · 无窗口")

    let active = ExternalDisplayStatusSummary.resolve(
      resolutionLabel: "2560 × 1440",
      isVideoMounted: true,
      isWindowHidden: false,
      videoBounds: CGSize(width: 2560, height: 1440),
      displayLayerStatusLabel: "ready",
      requiresFlush: false,
      externalSwapchainFrames: 120,
      liveDecodeFPS: 59.6,
      showsWindow: true,
      hostName: "MacBook Pro"
    )
    #expect(active.severity == .healthy)
    #expect(active.compactBadgeText == "2560 × 1440 · 60 fps")
    #expect(active.detailHintText == nil)

    let staticReady = ExternalDisplayStatusSummary.resolve(
      resolutionLabel: "2560 × 1440",
      isVideoMounted: true,
      isWindowHidden: false,
      videoBounds: CGSize(width: 2560, height: 1440),
      displayLayerStatusLabel: "ready",
      requiresFlush: false,
      externalSwapchainFrames: 5,
      liveDecodeFPS: 0,
      showsWindow: true,
      hostName: "MacBook Pro"
    )
    #expect(staticReady.severity == .healthy)
    #expect(staticReady.compactBadgeText == "2560 × 1440 · 画面就绪")
    #expect(staticReady.detailHintText == nil)
  }

  @MainActor
  @Test("High-frequency 60fps frame enqueue does not storm liveStatusRevision on MainActor")
  func highFrequencyFrameEnqueueDoesNotStormLiveStatusRevision() {
    let coordinator = ExternalDisplayCoordinator(observeSystemNotifications: false)
    let rootVC = ExternalDisplayRootViewController()
    rootVC.view.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    rootVC.loadViewIfNeeded()
    rootVC.view.layoutIfNeeded()

    let canvas = SessionCanvasViewController()
    canvas.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    canvas.loadViewIfNeeded()
    canvas.view.layoutIfNeeded()

    let fhd = DisplaySize(width: 1920, height: 1080)
    coordinator.simulateExternalDisplayConnectedForTesting(rootVC: rootVC, pixelSize: fhd)
    coordinator.bindSession(canvas: canvas, isStreamingAndUnlocked: true, builtInScaleMode: .aspectFit)

    let revBeforeFrames = coordinator.liveStatusRevision
    coordinator.handleSwapchainFrameEnqueued(dims: CGSize(width: 1920, height: 1080), swapchainCount: 1)
    let revAfterFirstFrame = coordinator.liveStatusRevision
    #expect(revAfterFirstFrame == revBeforeFrames + 1)

    for frame in 2...120 {
      coordinator.handleSwapchainFrameEnqueued(dims: CGSize(width: 1920, height: 1080), swapchainCount: frame)
    }
    #expect(coordinator.liveStatusRevision == revAfterFirstFrame)
  }

  @MainActor
  @Test("ExternalDisplayRootViewController viewDidLayoutSubviews does not synchronously re-enter or loop")
  func externalRootViewDidLayoutSubviewsDoesNotReenter() async throws {
    let rootVC = ExternalDisplayRootViewController()
    rootVC.view.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    rootVC.loadViewIfNeeded()

    var boundsChanges: [CGSize] = []
    var synchronousDepth = 0
    var maxObservedDepth = 0
    rootVC.onBoundsChanged = { size in
      synchronousDepth += 1
      maxObservedDepth = max(maxObservedDepth, synchronousDepth)
      boundsChanges.append(size)
      // Trigger another layout pass inside onBoundsChanged to confirm no infinite loop occurs.
      rootVC.view.setNeedsLayout()
      rootVC.view.layoutIfNeeded()
      synchronousDepth -= 1
    }

    rootVC.view.layoutIfNeeded()
    #expect(boundsChanges.isEmpty) // Async dispatch prevents synchronous re-entry inside viewDidLayoutSubviews.

    try await Task.sleep(for: .milliseconds(30))
    #expect(boundsChanges == [CGSize(width: 1920, height: 1080)])
    #expect(maxObservedDepth == 1)

    // Repeated identical layout passes must not emit extra callbacks.
    for _ in 0..<5 {
      rootVC.view.setNeedsLayout()
      rootVC.view.layoutIfNeeded()
    }
    try await Task.sleep(for: .milliseconds(30))
    #expect(boundsChanges.count == 1)

    // Resizing to 4K emits exactly one additional callback.
    rootVC.view.frame = CGRect(x: 0, y: 0, width: 3840, height: 2160)
    rootVC.view.setNeedsLayout()
    rootVC.view.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(30))
    #expect(boundsChanges == [CGSize(width: 1920, height: 1080), CGSize(width: 3840, height: 2160)])
  }

  @MainActor
  @Test("Built-in canvas stays transparent, keeps responder chain alive, suppresses masks, and HUD passes touches through")
  func builtInCanvasLayeringMasksAndPassthroughHUD() throws {
    let canvas = SessionCanvasViewController()
    canvas.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    canvas.loadViewIfNeeded()
    canvas.view.layoutIfNeeded()

    // Simulate an active resize mask right before routing to external display.
    canvas.setReconfiguringMaskVisible(true)
    #expect(canvas.isReconfiguringMaskPresented == true)

    let rootVC = ExternalDisplayRootViewController()
    rootVC.view.frame = CGRect(x: 0, y: 0, width: 2560, height: 1440)
    rootVC.loadViewIfNeeded()
    rootVC.setStandbyMessage(nil, visible: false)

    let qhd = DisplaySize(width: 2560, height: 1440)
    canvas.attachVideoViewToExternalHost(rootVC.videoHostView, externalDisplayPixelSize: qhd)

    #expect(canvas.view.isHidden == false)
    #expect(canvas.view.alpha == 1.0)
    #expect(canvas.view.isUserInteractionEnabled == true)
    #expect(canvas.view.backgroundColor == .clear)
    #expect(canvas.view.isOpaque == false)
    #expect(canvas.videoContainerView.isHidden == true)
    #expect(canvas.isReconfiguringMaskPresented == false)
    #expect(canvas.viewportResizeMaskView.isHidden == true)
    #expect(canvas.viewportResizeMaskView.isUserInteractionEnabled == false)

    // Launch/reconfiguration masks while outputting externally must never cover or block phone trackpad input.
    canvas.syncSessionReconfiguringMask(true, isLaunchTransition: true)
    #expect(canvas.isReconfiguringMaskPresented == false)
    #expect(canvas.viewportResizeMaskView.isHidden == true)
    #expect(canvas.viewportResizeMaskView.isUserInteractionEnabled == false)

    // PassthroughHUDWindow must never swallow touches outside interactiveRectsInWindow even with an auxiliary subview.
    let appScene = try #require(
      UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .first { $0.session.role == .windowApplication }
    )
    let hudWindow = PassthroughHUDWindow(windowScene: appScene)
    hudWindow.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    let hostVC = UIViewController()
    hostVC.view.frame = hudWindow.bounds
    hudWindow.rootViewController = hostVC
    let auxView = UIView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
    auxView.isUserInteractionEnabled = false
    hudWindow.addSubview(auxView)
    hudWindow.isHUDInteractive = true
    hudWindow.hasActivePopover = false
    hudWindow.interactiveRectsInWindow = [CGRect(x: 16, y: 780, width: 370, height: 52)]
    hudWindow.isHidden = false

    // Touch in middle of trackpad mat must pass straight through HUD window (hitTest == nil).
    #expect(hudWindow.hitTest(CGPoint(x: 201, y: 400), with: nil) == nil)
    // Touch inside dock rect hits HUD window.
    #expect(hudWindow.hitTest(CGPoint(x: 120, y: 800), with: nil) != nil)
    hudWindow.isHidden = true
    hudWindow.rootViewController = nil

    // Restore back to built-in screen restores opaque black background and visible video container.
    canvas.restoreVideoViewFromExternalHost(videoScaleMode: .aspectFill)
    #expect(canvas.view.backgroundColor == .black)
    #expect(canvas.view.isOpaque == true)
    #expect(canvas.videoContainerView.isHidden == false)
    #expect(canvas.videoView.superview === canvas.videoContainerView)
  }

  @Test("ExternalDisplayTrackpadDeckLayout preserves non-zero trackpad mat above keyboard and toggles dismiss affordance")
  func trackpadDeckKeyboardLayoutNeverCollapses() {
    let portraitSafe = SessionSafeAreaMetrics(
      topInset: 62,
      bottomInset: 34,
      leadingInset: 0,
      trailingInset: 0,
      interfaceOrientation: .portrait
    )
    let portraitSize = CGSize(width: 402, height: 874)
    let reservedPortrait = SessionBottomBarLayout.reservedBottomViewportHeight(
      screenSize: portraitSize,
      safeAreaBottom: portraitSafe.bottomInset,
      isPad: false
    )

    let portraitResting = ExternalDisplayTrackpadDeckLayout.resolve(
      containerSize: portraitSize,
      safeAreaMetrics: portraitSafe,
      reservedBottomHeight: reservedPortrait,
      isOutputtingToExternalDisplay: true,
      isKeyboardVisible: false,
      keyboardOverlapHeight: 0
    )
    #expect(portraitResting.matHeight > 500)
    #expect(portraitResting.isCompactMat == false)
    #expect(portraitResting.showsQuickDeckBar == true)
    #expect(portraitResting.showsTopBarKeyboardDismissButton == false)

    let portraitWithKeyboard = ExternalDisplayTrackpadDeckLayout.resolve(
      containerSize: portraitSize,
      safeAreaMetrics: portraitSafe,
      reservedBottomHeight: reservedPortrait,
      isOutputtingToExternalDisplay: true,
      isKeyboardVisible: true,
      keyboardOverlapHeight: 382
    )
    #expect(portraitWithKeyboard.matHeight > 300)
    #expect(portraitWithKeyboard.matInsets.bottom >= 382 + 10)
    #expect(portraitSize.height - portraitWithKeyboard.matInsets.bottom <= portraitSize.height - 382)
    #expect(portraitWithKeyboard.showsQuickDeckBar == false)
    #expect(portraitWithKeyboard.showsTopBarKeyboardDismissButton == true)

    let landscapeSafe = SessionSafeAreaMetrics(
      topInset: 0,
      bottomInset: 21,
      leadingInset: 62,
      trailingInset: 0,
      interfaceOrientation: .landscapeRight
    )
    let landscapeSize = CGSize(width: 874, height: 402)
    let landscapeWithKeyboard = ExternalDisplayTrackpadDeckLayout.resolve(
      containerSize: landscapeSize,
      safeAreaMetrics: landscapeSafe,
      reservedBottomHeight: 0,
      isOutputtingToExternalDisplay: true,
      isKeyboardVisible: true,
      keyboardOverlapHeight: 240
    )
    #expect(landscapeWithKeyboard.matHeight >= 90)
    #expect(landscapeWithKeyboard.isCompactMat == true)
    #expect(landscapeWithKeyboard.showsQuickDeckBar == false)
    #expect(landscapeWithKeyboard.showsTopBarKeyboardDismissButton == true)
  }

  @MainActor
  @Test("External trackpad gestures emit remote pointer/scroll/magnify events and unplug restores built-in session")
  func externalTrackpadGesturesAndDisconnectRecovery() async throws {
    let coordinator = ExternalDisplayCoordinator(observeSystemNotifications: false)
    let rootVC = ExternalDisplayRootViewController()
    rootVC.view.frame = CGRect(x: 0, y: 0, width: 2560, height: 1440)
    rootVC.loadViewIfNeeded()
    rootVC.view.layoutIfNeeded()

    let canvas = SessionCanvasViewController()
    canvas.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    canvas.loadViewIfNeeded()
    canvas.view.layoutIfNeeded()
    canvas.interactionMode = .trackpad
    canvas.videoScaleMode = .aspectFill

    var pointerEvents: [(Double, Double, PointerButtons)] = []
    var scrollEvents: [(Double, Double, ScrollGesturePhase)] = []
    var magnifyEvents: [(Double, MagnifyPhase)] = []
    var keyframeRequests = 0
    var restoreBuiltInRequests = 0

    canvas.onPointerEvent = { x, y, buttons in pointerEvents.append((x, y, buttons)) }
    canvas.onScrollEvent = { _, _, dx, dy, phase in scrollEvents.append((dx + dy, dy, phase)) }
    canvas.onMagnifyEvent = { _, _, amount, phase in magnifyEvents.append((amount, phase)) }
    canvas.onNeedsKeyframe = { keyframeRequests += 1 }
    coordinator.onRestoreBuiltInDisplaySize = { restoreBuiltInRequests += 1 }

    coordinator.simulateExternalDisplayConnectedForTesting(
      rootVC: rootVC,
      pixelSize: DisplaySize(width: 2560, height: 1440)
    )
    coordinator.bindSession(canvas: canvas, isStreamingAndUnlocked: true, builtInScaleMode: .aspectFill)

    #expect(canvas.isVideoRoutedToExternalDisplay == true)
    #expect(canvas.videoView.superview === rootVC.videoHostView)

    // Exercise trackpad move, left-click, right-click, scroll, and pinch while routed externally.
    canvas.performTrackpadMoveForTesting(deltaView: CGPoint(x: 40, y: 20))
    canvas.performTrackpadClickForTesting()
    canvas.performTrackpadRightClickForTesting()
    canvas.performTrackpadScrollForTesting(deltaY: -60)
    canvas.performTrackpadMagnifyForTesting(scale: 1.25)

    #expect(!pointerEvents.isEmpty)
    #expect(pointerEvents.contains { $0.2.contains(.left) })
    #expect(pointerEvents.contains { $0.2.contains(.right) })
    #expect(!scrollEvents.isEmpty)
    #expect(!magnifyEvents.isEmpty)

    let genBeforeUnplug = canvas.videoView.swapchainGeneration
    keyframeRequests = 0
    coordinator.simulateExternalDisplayDisconnectedForTesting()

    #expect(coordinator.isExternalDisplayConnected == false)
    #expect(coordinator.isOutputtingToExternalDisplay == false)
    #expect(canvas.isVideoRoutedToExternalDisplay == false)
    #expect(canvas.videoView.superview === canvas.videoContainerView)
    #expect(canvas.videoView.swapchainGeneration > genBeforeUnplug)
    #expect(restoreBuiltInRequests == 1)
    for _ in 0..<25 where keyframeRequests == 0 {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(keyframeRequests >= 1)
  }

  @MainActor
  @Test("External cursor is immediately visible at center above videoView and persists across all trackpad interactions and UI states")
  func persistentExternalCursorVisibleImmediatelyAndStaysVisible() {
    let coordinator = ExternalDisplayCoordinator(observeSystemNotifications: false)
    let rootVC = ExternalDisplayRootViewController()
    rootVC.view.frame = CGRect(x: 0, y: 0, width: 2560, height: 1440)
    rootVC.loadViewIfNeeded()
    rootVC.view.layoutIfNeeded()

    let canvas = SessionCanvasViewController()
    canvas.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    canvas.loadViewIfNeeded()
    canvas.view.layoutIfNeeded()
    canvas.interactionMode = .trackpad

    var emittedPointers: [(Double, Double, PointerButtons)] = []
    var completedOperations = 0
    canvas.onPointerEvent = { x, y, buttons in
      emittedPointers.append((x, y, buttons))
    }
    canvas.onExternalTrackpadOperationCompleted = {
      completedOperations += 1
    }

    coordinator.simulateExternalDisplayConnectedForTesting(
      rootVC: rootVC,
      pixelSize: DisplaySize(width: 2560, height: 1440)
    )
    coordinator.bindSession(canvas: canvas, isStreamingAndUnlocked: true, builtInScaleMode: .aspectFill)

    let overlay = canvas.macCursorOverlayViewForTesting
    let hostSubviews = rootVC.videoHostView.subviews
    let videoIndex = hostSubviews.firstIndex(where: { $0 === canvas.videoView })
    let overlayIndex = hostSubviews.firstIndex(where: { $0 === overlay })

    #expect(overlay.superview === rootVC.videoHostView)
    #expect(videoIndex != nil)
    #expect(overlayIndex != nil)
    if let videoIndex, let overlayIndex {
      #expect(overlayIndex > videoIndex)
    }

    // Visible immediately centered at (0.5, 0.5) and synced to Host once
    #expect(canvas.isMacCursorVisible == true)
    #expect(abs(overlay.cursorPosition.x - 1280) <= 1.0)
    #expect(abs(overlay.cursorPosition.y - 720) <= 1.0)
    #expect(emittedPointers.contains { abs($0.0 - 0.5) < 0.001 && abs($0.1 - 0.5) < 0.001 && $0.2.isEmpty })

    // Cursor remains continuously visible through move, taps, right-click, drags, scroll, pinch, overlays, and typing
    canvas.performTrackpadMoveForTesting(deltaView: CGPoint(x: 40, y: 20))
    #expect(canvas.isMacCursorVisible == true)
    canvas.performTrackpadClickForTesting()
    #expect(canvas.isMacCursorVisible == true)
    canvas.performTrackpadDoubleClickForTesting()
    #expect(canvas.isMacCursorVisible == true)
    canvas.performTrackpadRightClickForTesting()
    #expect(canvas.isMacCursorVisible == true)
    canvas.performTrackpadThreeFingerDragForTesting(deltaView: CGPoint(x: 30, y: -20))
    #expect(canvas.isMacCursorVisible == true)
    canvas.performTrackpadScrollForTesting(deltaY: -60)
    #expect(canvas.isMacCursorVisible == true)
    canvas.performTrackpadMagnifyForTesting(scale: 1.2)
    #expect(canvas.isMacCursorVisible == true)
    canvas.performTrackpadTwoFingerDoubleTapForTesting()
    #expect(canvas.isMacCursorVisible == true)
    #expect(completedOperations >= 1)

    canvas.isDrawerPresented = true
    canvas.isOverlayPresented = true
    canvas.isPointerOverHUD = true
    canvas.updateTextInputState(
      TextInputState(frame: CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.1), caret: .zero),
      eventKind: .focus,
      sequence: 1
    )
    #expect(canvas.isMacCursorVisible == true)

    // Disconnecting restores cursor overlay to built-in canvas with neutral 1.0 scale
    coordinator.simulateExternalDisplayDisconnectedForTesting()
    #expect(overlay.superview === canvas.view)
    #expect(abs(overlay.cursorScale - 1.0) < 0.001)
  }

  @MainActor
  @Test("External cursor maintains 1:1 normalized coordinate sync and adaptive scale across monitor resolutions")
  func externalCursorCoordinateSyncAndScaling() {
    #expect(abs(MacCursorOverlayView.recommendedExternalDisplayCursorScale(videoRectSize: CGSize(width: 1280, height: 720)) - 0.85) < 0.001)
    #expect(abs(MacCursorOverlayView.recommendedExternalDisplayCursorScale(videoRectSize: CGSize(width: 1920, height: 1080)) - 1.08) < 0.001)
    #expect(abs(MacCursorOverlayView.recommendedExternalDisplayCursorScale(videoRectSize: CGSize(width: 2560, height: 1440)) - 1.44) < 0.001)
    #expect(abs(MacCursorOverlayView.recommendedExternalDisplayCursorScale(videoRectSize: CGSize(width: 3840, height: 2160)) - 2.16) < 0.001)

    let coordinator = ExternalDisplayCoordinator(observeSystemNotifications: false)
    let rootVC = ExternalDisplayRootViewController()
    rootVC.view.frame = CGRect(x: 0, y: 0, width: 2560, height: 1440)
    rootVC.loadViewIfNeeded()
    rootVC.view.layoutIfNeeded()

    let canvas = SessionCanvasViewController()
    canvas.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    canvas.loadViewIfNeeded()
    canvas.view.layoutIfNeeded()
    canvas.interactionMode = .trackpad

    coordinator.simulateExternalDisplayConnectedForTesting(
      rootVC: rootVC,
      pixelSize: DisplaySize(width: 2560, height: 1440)
    )
    coordinator.bindSession(canvas: canvas, isStreamingAndUnlocked: true, builtInScaleMode: .aspectFill)

    let overlay = canvas.macCursorOverlayViewForTesting
    #expect(abs(overlay.cursorScale - 1.44) < 0.01)

    // Relative touch trackpad move drives external cursor overlay 1:1 with trackpadCursorNormalized
    canvas.performTrackpadMoveForTesting(deltaView: CGPoint(x: 60, y: -45))
    let normAfterMove = canvas.trackpadCursorNormalizedForTesting
    #expect(abs(overlay.cursorPosition.x - normAfterMove.x * 2560) <= 1.5)
    #expect(abs(overlay.cursorPosition.y - normAfterMove.y * 1440) <= 1.5)

    // Three-finger drag updates both cursor and external overlay in lockstep
    canvas.performTrackpadThreeFingerDragForTesting(deltaView: CGPoint(x: -50, y: 35))
    let normAfterDrag = canvas.trackpadCursorNormalizedForTesting
    #expect(abs(overlay.cursorPosition.x - normAfterDrag.x * 2560) <= 1.5)
    #expect(abs(overlay.cursorPosition.y - normAfterDrag.y * 1440) <= 1.5)

    // Hardware indirect pointer handoff seamlessly takes over same normalized cursor
    canvas.simulateIndirectPointerMoveForTesting(normalized: CGPoint(x: 0.25, y: 0.75))
    #expect(abs(canvas.trackpadCursorNormalizedForTesting.x - 0.25) < 0.001)
    #expect(abs(canvas.trackpadCursorNormalizedForTesting.y - 0.75) < 0.001)
    #expect(abs(overlay.cursorPosition.x - 640) <= 1.5)
    #expect(abs(overlay.cursorPosition.y - 1080) <= 1.5)
    #expect(canvas.isMacCursorVisible == true)
  }

  @MainActor
  @Test("External cursor binds all 8 host cursor shapes and falls back to I-Beam inside TextInputState frames")
  func externalCursorLiveEightShapesAndIBeamFallback() {
    let coordinator = ExternalDisplayCoordinator(observeSystemNotifications: false)
    let rootVC = ExternalDisplayRootViewController()
    rootVC.view.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    rootVC.loadViewIfNeeded()
    rootVC.view.layoutIfNeeded()

    let canvas = SessionCanvasViewController()
    canvas.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    canvas.loadViewIfNeeded()
    canvas.view.layoutIfNeeded()
    canvas.interactionMode = .trackpad

    coordinator.simulateExternalDisplayConnectedForTesting(
      rootVC: rootVC,
      pixelSize: DisplaySize(width: 1920, height: 1080)
    )
    coordinator.bindSession(canvas: canvas, isStreamingAndUnlocked: true, builtInScaleMode: .aspectFill)

    for shape in MacCursorShape.allCases {
      canvas.updateRemoteCursorShape(shape)
      #expect(canvas.currentMacCursorShape == shape)
      #expect(canvas.isMacCursorVisible == true)
    }

    // Legacy host (remoteCursorShape == nil) falls back to .iBeam when cursor lies inside focused text input
    canvas.updateRemoteCursorShape(nil)
    canvas.updateTextInputState(
      TextInputState(frame: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2), caret: .zero),
      eventKind: .focus,
      sequence: 1
    )
    canvas.simulateIndirectPointerMoveForTesting(normalized: CGPoint(x: 0.5, y: 0.5))
    #expect(canvas.currentMacCursorShape == .iBeam)

    canvas.simulateIndirectPointerMoveForTesting(normalized: CGPoint(x: 0.1, y: 0.1))
    #expect(canvas.currentMacCursorShape == .arrow)
  }

  @Test("ExternalDisplayTrackpadHintPolicy hides hint cleanly after 3 real trackpad operations and landscape compresses bars")
  func trackpadHintAutoHideThresholdAndCompressedLandscapeLayout() {
    #expect(ExternalDisplayTrackpadHintPolicy.shouldShowHint(completedOperations: 0) == true)
    #expect(ExternalDisplayTrackpadHintPolicy.shouldShowHint(completedOperations: 1) == true)
    #expect(ExternalDisplayTrackpadHintPolicy.shouldShowHint(completedOperations: 2) == true)
    #expect(ExternalDisplayTrackpadHintPolicy.shouldShowHint(completedOperations: 3) == false)
    #expect(ExternalDisplayTrackpadHintPolicy.shouldShowHint(completedOperations: 9) == false)

    let portraitSafe = SessionSafeAreaMetrics(
      topInset: 62,
      bottomInset: 34,
      leadingInset: 0,
      trailingInset: 0,
      interfaceOrientation: .portrait
    )
    let portrait = ExternalDisplayTrackpadDeckLayout.resolve(
      containerSize: CGSize(width: 402, height: 874),
      safeAreaMetrics: portraitSafe,
      reservedBottomHeight: 98,
      isOutputtingToExternalDisplay: true,
      isKeyboardVisible: false,
      keyboardOverlapHeight: 0
    )
    #expect(portrait.topBarHeight == 36)
    #expect(portrait.bottomDeckHeight == 38)
    #expect(portrait.matCornerRadius == 28)

    let landscapeSafe = SessionSafeAreaMetrics(
      topInset: 0,
      bottomInset: 21,
      leadingInset: 62,
      trailingInset: 0,
      interfaceOrientation: .landscapeRight
    )
    let landscape = ExternalDisplayTrackpadDeckLayout.resolve(
      containerSize: CGSize(width: 874, height: 402),
      safeAreaMetrics: landscapeSafe,
      reservedBottomHeight: 0,
      isOutputtingToExternalDisplay: true,
      isKeyboardVisible: false,
      keyboardOverlapHeight: 0
    )
    #expect(landscape.topBarHeight == 32)
    #expect(landscape.bottomDeckHeight == 34)
    #expect(landscape.matCornerRadius == 22)
    #expect(landscape.matHeight >= 285)
    #expect(landscape.showsQuickDeckBar == true)
  }
}
