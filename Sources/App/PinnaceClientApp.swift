import PinnaceProtocol
import SwiftUI
import UIKit

#if DEBUG
extension Notification.Name {
  static let veilDebugCommand = Notification.Name("veil.debugCommand")
}
#endif

@MainActor
final class AppOrientationDelegate: UIResponder, UIApplicationDelegate {
  #if DEBUG
  static var debugForcedOrientationMask: UIInterfaceOrientationMask?

  static func applyDebugOrientation(_ mask: UIInterfaceOrientationMask?) {
    debugForcedOrientationMask = mask
    guard let windowScene = UIApplication.shared.connectedScenes
      .compactMap({ $0 as? UIWindowScene })
      .first(where: { $0.session.role == .windowApplication })
    else { return }
    for window in windowScene.windows {
      var vc = window.rootViewController
      while let current = vc {
        current.setNeedsUpdateOfSupportedInterfaceOrientations()
        vc = current.presentedViewController
      }
    }
    let targetMask = mask ?? .all
    windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: targetMask))
    DispatchQueue.main.async {
      for window in windowScene.windows {
        var vc = window.rootViewController
        while let current = vc {
          current.setNeedsUpdateOfSupportedInterfaceOrientations()
          vc = current.presentedViewController
        }
      }
      windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: targetMask))
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(350)) {
      for window in windowScene.windows {
        window.rootViewController?.view.setNeedsLayout()
        window.rootViewController?.view.layoutIfNeeded()
      }
      NotificationCenter.default.post(name: UIDevice.orientationDidChangeNotification, object: UIDevice.current)
    }
  }
  #endif

  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    ExternalDisplayCoordinator.shared.startMonitoringIfNeeded()
    return true
  }

  static func sceneConfiguration(for role: UISceneSession.Role) -> UISceneConfiguration {
    if ExternalDisplayCoordinator.isExternalDisplayRole(role) {
      let configuration = UISceneConfiguration(
        name: ExternalDisplayCoordinator.sceneConfigurationName,
        sessionRole: role
      )
      configuration.delegateClass = ExternalDisplaySceneDelegate.self
      return configuration
    }
    return UISceneConfiguration(
      name: nil,
      sessionRole: role
    )
  }

  func application(
    _ application: UIApplication,
    configurationForConnecting connectingSceneSession: UISceneSession,
    options: UIScene.ConnectionOptions
  ) -> UISceneConfiguration {
    let configuration = Self.sceneConfiguration(for: connectingSceneSession.role)
    ExternalDisplayCoordinator.shared.recordSceneConfigurationRequest(
      role: connectingSceneSession.role,
      delegatedToExternal: configuration.delegateClass === ExternalDisplaySceneDelegate.self
    )
    return configuration
  }

  func application(
    _ application: UIApplication,
    supportedInterfaceOrientationsFor window: UIWindow?
  ) -> UIInterfaceOrientationMask {
    #if DEBUG
    if let forced = Self.debugForcedOrientationMask {
      return forced
    }
    #endif
    let defaultMask: UIInterfaceOrientationMask =
      UIDevice.current.userInterfaceIdiom == .pad ? .all : .allButUpsideDown
    #if DEBUG
    return M0Fixtures.forceLandscape ? .landscapeRight : defaultMask
    #else
    return defaultMask
    #endif
  }

  override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
    if action == #selector(performRemoteMenuKeyCommand(_:)),
       let activeButton = NativeMenuHostButton.activePresentedButton
    {
      return activeButton.canPerformAction(action, withSender: sender)
    }
    return super.canPerformAction(action, withSender: sender)
  }

  @objc func performRemoteMenuKeyCommand(_ sender: UICommand) {
    NativeMenuHostButton.activePresentedButton?.performRemoteMenuKeyCommand(sender)
  }
}

@main
struct PinnaceClientApp: App {
  @UIApplicationDelegateAdaptor(AppOrientationDelegate.self) private var orientationDelegate
  @State private var settings = AppSettings()
  @State private var browser = BonjourHostBrowser()
  @State private var tailnetService = TailnetService.shared
  @State private var cloudflareService = CloudflareRemoteService.shared

  private let loadedIdentity: LoadedIdentity
  private let trustedStore: TrustedHostStore
  @State private var session: PinnaceSessionClient

  init() {
    let identityStore = IdentityStore()
    let loaded = (try? identityStore.loadOrCreate()) ?? {
      let generated = try! TransportIdentity.generate()
      return LoadedIdentity(identity: generated, key: generated.key, backend: .simulatorFallback)
    }()
    let store = TrustedHostStore()
    let bonjourBrowser = BonjourHostBrowser()
    self._browser = State(initialValue: bonjourBrowser)
    self.loadedIdentity = loaded
    self.trustedStore = store
    self._session = State(
      initialValue: PinnaceSessionClient(
        identity: loaded.identity,
        trustedStore: store,
        tailnetService: TailnetService.shared,
        cloudflareService: CloudflareRemoteService.shared,
        bonjourBrowser: bonjourBrowser
      )
    )
  }

  private static func parsePrefillEndpoint() -> (host: String, port: String)? {
    let args = ProcessInfo.processInfo.arguments
    guard let idx = args.firstIndex(of: "-ui-prefill-host"), idx + 1 < args.count else {
      return nil
    }
    let raw = args[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines)
    guard !raw.isEmpty else { return nil }
    if let colon = raw.lastIndex(of: ":") {
      let host = String(raw[..<colon])
      let port = String(raw[raw.index(after: colon)...])
      return (host, port.isEmpty ? "5988" : port)
    }
    return (raw, "5988")
  }

  var body: some Scene {
    let prefill = Self.parsePrefillEndpoint()
    #if DEBUG
    let useFixtures = M0Fixtures.isEnabled
    #else
    let useFixtures = false
    #endif
    WindowGroup {
      HostListView(
        identity: loadedIdentity,
        trustedStore: trustedStore,
        browser: browser,
        session: session,
        settings: settings,
        tailnetService: tailnetService,
        cloudflareService: cloudflareService,
        useFixtures: useFixtures,
        openAddOnLaunch: ProcessInfo.processInfo.arguments.contains("-ui-open-add-mac"),
        openSettingsOnLaunch: ProcessInfo.processInfo.arguments.contains("-ui-open-settings"),
        prefillHost: prefill?.host,
        prefillPort: prefill?.port ?? ""
      )
      .background {
        ExternalDisplaySceneAccessoryBridge(coordinator: ExternalDisplayCoordinator.shared)
          .allowsHitTesting(false)
      }
      .onOpenURL { url in
        cloudflareService.handleOAuthCallback(url)
      }
      .task {
        ExternalDisplayCoordinator.shared.startMonitoringIfNeeded()
        #if DEBUG
        if M0Fixtures.forceLandscape,
           let windowScene = UIApplication.shared.connectedScenes
             .compactMap({ $0 as? UIWindowScene })
             .first(where: { $0.session.role == .windowApplication })
        {
          windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
        }
        if ProcessInfo.processInfo.arguments.contains("-ui-test-hooks") {
          await Self.runDebugCommandLoop(session: session)
        }
        #endif
      }
    }
  }

  #if DEBUG
  @MainActor
  private static func runDebugCommandLoop(session: PinnaceSessionClient) async {
    guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
      return
    }
    let cmdURL = docs.appendingPathComponent("debug-cmd.txt")
    while !Task.isCancelled {
      if FileManager.default.fileExists(atPath: cmdURL.path),
         let raw = try? String(contentsOf: cmdURL, encoding: .utf8)
      {
        try? FileManager.default.removeItem(at: cmdURL)
        let cmd = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cmd == "disconnect" {
          session.disconnect()
        } else if cmd == "rotate:landscape" {
          AppOrientationDelegate.applyDebugOrientation(.landscapeRight)
        } else if cmd == "rotate:landscapeLeft" {
          AppOrientationDelegate.applyDebugOrientation(.landscapeLeft)
        } else if cmd == "rotate:portrait" {
          AppOrientationDelegate.applyDebugOrientation(.portrait)
        } else if cmd == "rotate:auto" {
          AppOrientationDelegate.applyDebugOrientation(nil)
        } else if cmd.hasPrefix("openApp:") {
          let path = String(cmd.dropFirst("openApp:".count))
          session.openApp(path: path)
        } else if cmd.hasPrefix("click:") {
          let parts = cmd.dropFirst("click:".count).split(separator: ",")
          if parts.count == 2, let x = Double(parts[0]), let y = Double(parts[1]) {
            session.sendPointer(x: x, y: y, buttons: [])
            session.sendPointer(x: x, y: y, buttons: .left)
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(25)) {
              session.sendPointer(x: x, y: y, buttons: [])
            }
          }
        } else if cmd.hasPrefix("dumpTelemetry:") {
          let fileName = String(cmd.dropFirst("dumpTelemetry:".count))
          session.telemetry.writeJSONSnapshot(fileName: fileName)
        } else if !cmd.isEmpty {
          NotificationCenter.default.post(name: .veilDebugCommand, object: cmd)
        }
      }
      try? await Task.sleep(for: .milliseconds(100))
    }
  }
  #endif
}
