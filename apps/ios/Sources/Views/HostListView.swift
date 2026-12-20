import PinnaceProtocol
import SwiftUI
import UIKit

/// Adaptive Light/Dark Device List with iOS 26 Liquid Glass chrome, native `.contextMenu`,
/// in-place connection failure recovery, and 0.35s Zoom navigation transition into session.
public struct HostListView: View {
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.verticalSizeClass) private var verticalSizeClass
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.scenePhase) private var scenePhase
  @Namespace private var hostHeroNamespace
  @Namespace private var bottomCardMorphNamespace
  @Namespace private var sheetTransitionNamespace

  private enum SheetTransitionSourceID {
    static let addMac = "sheetSource-addMac"
    static let settings = "sheetSource-settings"
    static let nearbyDiscovery = "sheetSource-nearbyDiscovery"
  }

  private enum ActiveSheet: Identifiable, Equatable {
    case addMac(
      initialHosts: [String] = [],
      initialPort: String = "",
      initialEndpoints: [HostEndpoint] = [],
      initialName: String = ""
    )
    case editHost(host: TrustedHost, reconnectOnSave: Bool)
    case settings

    var id: String {
      switch self {
      case .addMac(let hosts, let port, let endpoints, let name):
        "addMac-\(hosts.joined(separator: ","))-\(port)-\(endpoints.map(\.id).joined(separator: ","))-\(name)"
      case .editHost(let host, let reconnect):
        "editHost-\(host.hostKey)-\(reconnect)"
      case .settings:
        "settings"
      }
    }
  }

  private enum ConnectionOverlayContent {
    case active(host: TrustedHost, phase: ConnectionOverlayPhase)
    case failed(ConnectionTransitionController.FailedConnectionContext)
  }

  public let identity: LoadedIdentity
  public let trustedStore: TrustedHostStore
  public let browser: BonjourHostBrowser
  public let session: PinnaceSessionClient
  @Bindable public var settings: AppSettings
  public let tailnetService: TailnetService
  public let cloudflareService: CloudflareRemoteService

  private let useFixtures: Bool
  private let openAddOnLaunch: Bool
  private let openSettingsOnLaunch: Bool
  private let prefillHost: String?
  private let prefillPort: String
  @State private var hosts: [TrustedHost] = []
  @State private var searchText: String = ""
  @State private var onlineStatus: [String: ProbeResult.AdmissionStatus] = [:]
  @State private var failedHosts: Set<String> = []
  @State private var previewImages: [String: UIImage] = [:]
  @State private var compactGridMode = true
  @State private var regularGridMode = false
  @State private var isWallModeActive = false
  @State private var hostProbeMeta: [String: HostWallProbeMeta] = [:]
  @State private var lastWallRefreshAt: Date? = nil
  @State private var activeSheet: ActiveSheet?
  @State private var didApplyLaunchSheet = false
  @State private var confirmingRemoveHost: TrustedHost?
  @State private var isProbingAll = false
  @State private var lastProbeAt: Date?
  @State private var showConnectingPreview: Bool
  @State private var connectionThumbnailRect: CGRect = .zero
  @State private var isZoomScrimExpanded: Bool = false
  @State private var hostCardRects: [String: CGRect] = [:]
  @State private var hostThumbRects: [String: CGRect] = [:]
  @State private var lastNonEmptyRouteText: String? = nil
  @State private var rootStageSize: CGSize = CGSize(width: 402, height: 874)
  @State private var lastConnectedHeroHostKey: String? = nil
  @State private var activePairingZoomSourceID: String = SheetTransitionSourceID.addMac
  @State private var transitionController = ConnectionTransitionController()
  @State private var keyboardObserver = KeyboardHeightObserver()
  @State private var dismissUnlockKeyboardTrigger: Int = 0
  @State private var systemColorScheme: ColorScheme = SystemColorSchemeObserverView.currentSystemColorScheme()

  private let prober = HostProber()

  public init(
    identity: LoadedIdentity,
    trustedStore: TrustedHostStore,
    browser: BonjourHostBrowser,
    session: PinnaceSessionClient,
    settings: AppSettings,
    tailnetService: TailnetService = .shared,
    cloudflareService: CloudflareRemoteService = .shared,
    useFixtures: Bool = false,
    openAddOnLaunch: Bool = false,
    openSettingsOnLaunch: Bool = false,
    prefillHost: String? = nil,
    prefillPort: String = ""
  ) {
    self.identity = identity
    self.trustedStore = trustedStore
    self.browser = browser
    self.session = session
    self.settings = settings
    self.tailnetService = tailnetService
    self.cloudflareService = cloudflareService
    self.useFixtures = useFixtures
    self.openAddOnLaunch = openAddOnLaunch
    self.openSettingsOnLaunch = openSettingsOnLaunch
    self.prefillHost = prefillHost
    self.prefillPort = prefillPort
    self._showConnectingPreview = State(
      initialValue: ProcessInfo.processInfo.arguments.contains("-ui-connecting-preview")
    )
    self._activeSheet = State(initialValue: nil)
  }

  private func hasCloudflareHost(_ host: TrustedHost) -> Bool {
    cloudflareService.host(forKey: host.hostKey) != nil
  }

  private func hasEmbeddedTailnetPeer(_ host: TrustedHost) -> Bool {
    guard tailnetService.isEmbeddedConnected else { return false }
    return tailnetService.matchingPeerIP(for: host.addresses, hostName: host.name) != nil
  }

  private func isHostRemoteAvailable(_ host: TrustedHost) -> Bool {
    hasCloudflareHost(host) || hasEmbeddedTailnetPeer(host)
  }

  private func isHostOnline(_ host: TrustedHost) -> Bool {
    if useFixtures { return true }
    if session.isActiveStreamingSession,
       session.activeHostKey == host.hostKey,
       transitionController.isSessionPresented
    {
      return true
    }
    if onlineStatus[host.hostKey]?.isOnline == true {
      return true
    }
    return isHostRemoteAvailable(host)
  }

  private func hostAddressSubtitle(for host: TrustedHost) -> String {
    if let first = host.addresses.first {
      return first.displayString
    }
    if let cfHost = cloudflareService.host(forKey: host.hostKey) {
      if let firstAddr = cfHost.addresses.first, !firstAddr.isEmpty {
        return firstAddr
      }
      return "Cloudflare 远程信令"
    }
    if let peerIP = tailnetService.matchingPeerIP(for: host.addresses, hostName: host.name) {
      return peerIP
    }
    return host.primaryAddressLabel
  }

  private var sortedHosts: [TrustedHost] {
    hosts.sorted { lhs, rhs in
      if lhs.isPinned != rhs.isPinned {
        return lhs.isPinned
      }
      if lhs.isPinned && rhs.isPinned {
        return lhs.lastConnectedAt > rhs.lastConnectedAt
      }
      let lhsOnline = isHostOnline(lhs)
      let rhsOnline = isHostOnline(rhs)
      if lhsOnline != rhsOnline {
        return lhsOnline
      }
      return lhs.lastConnectedAt > rhs.lastConnectedAt
    }
  }

  private var filteredHosts: [TrustedHost] {
    let base = sortedHosts
    let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !query.isEmpty else { return base }
    return base.filter { host in
      host.displayName.lowercased().contains(query)
        || host.name.lowercased().contains(query)
        || host.addresses.contains(where: { $0.host.lowercased().contains(query) })
    }
  }

  private var nearbyUnpairedHosts: [DiscoveredHost] {
    guard !useFixtures else { return [] }
    let knownKeys = Set(hosts.map(\.hostKey))
    let knownAddresses = Set(hosts.flatMap { $0.addresses.map { $0.host.lowercased() } })
    return browser.hosts.filter { item in
      if let key = item.hostKey, !key.isEmpty {
        return !knownKeys.contains(key)
      }
      return !knownAddresses.contains(item.hostAddress.lowercased())
    }
  }

  private var isPadDevice: Bool {
    UIDevice.current.userInterfaceIdiom == .pad
  }

  private var isRegularWidth: Bool {
    horizontalSizeClass == .regular
  }

  private var isCompactLandscape: Bool {
    verticalSizeClass == .compact
  }

  private var isLandscapeLayout: Bool {
    isCompactLandscape || rootStageSize.width > rootStageSize.height
  }

  private var useRegularSheetLayout: Bool {
    isPadDevice || (horizontalSizeClass == .regular && verticalSizeClass != .compact)
  }

  private var isGridActive: Bool {
    isPadDevice ? regularGridMode : compactGridMode
  }

  private var shouldPollMultiHostWall: Bool {
    !useFixtures
      && isWallModeActive
      && !hosts.isEmpty
      && scenePhase == .active
      && !transitionController.isSessionPresented
      && activeOverlayContent == nil
      && !transitionController.isPairingSheetPresented
      && activeSheet == nil
      && confirmingRemoveHost == nil
  }

  private var wallTileItems: [HostWallTileItem] {
    filteredHosts.map { host in
      let isLocked: Bool = if case .trusted(let info) = onlineStatus[host.hostKey], info.locked != nil {
        true
      } else {
        false
      }
      let isActiveSession = session.isActiveStreamingSession
        && session.activeHostKey == host.hostKey
        && transitionController.isSessionPresented
      let meta = hostProbeMeta[host.hostKey]
      let routeBadge: String? = {
        if let meta {
          let kindLabel = ConnectionRouteDescriptor.resolve(
            peerIP: meta.endpoint.host,
            endpointHost: meta.endpoint.host,
            fallbackHost: host.addresses.first?.host
          )?.kindLabel ?? meta.carrier.displayName
          return meta.rttMs > 0 ? "\(kindLabel) · \(meta.rttMs)ms" : kindLabel
        }
        if hasCloudflareHost(host) {
          return "Cloudflare"
        }
        if hasEmbeddedTailnetPeer(host) {
          return "Tailscale"
        }
        return nil
      }()
      return HostWallTileItem(
        host: host,
        previewImage: previewImages[host.hostKey],
        isOnline: isHostOnline(host),
        isLocked: isLocked,
        isOffline: isHostOffline(host),
        isConnecting: isHostConnecting(host),
        isActiveSession: isActiveSession,
        statusText: cardStatus(for: host).text,
        errorText: transitionController.errorText(for: host.hostKey),
        routeBadgeText: routeBadge,
        addressSubtitle: hostAddressSubtitle(for: host),
        lastUpdatedAt: meta?.updatedAt
      )
    }
  }

  private var activeOverlayContent: ConnectionOverlayContent? {
    if showConnectingPreview, let first = sortedHosts.first {
      return .active(host: first, phase: .connecting(hostKey: first.hostKey))
    }
    switch transitionController.overlayPhase {
    case .idle:
      if let failed = transitionController.failedContext {
        return .failed(failed)
      }
      return nil
    case .connecting(let hostKey), .preparing(let hostKey), .unlocking(let hostKey), .zooming(let hostKey):
      if let host = transitionController.activeHost ?? hosts.first(where: { $0.hostKey == hostKey }) {
        return .active(host: host, phase: transitionController.overlayPhase)
      }
      return nil
    }
  }

  private var activePreviewImageForSession: UIImage? {
    if let key = transitionController.activeHost?.hostKey ?? session.activeHostKey,
       let img = previewImages[key]
    {
      return img
    }
    return nil
  }

  private var liftedHeroHostKey: String? {
    guard !reduceMotion, let overlay = activeOverlayContent else { return nil }
    let hostKey: String = switch overlay {
    case .active(let host, _): host.hostKey
    case .failed(let ctx): ctx.host.hostKey
    }
    return hosts.contains(where: { $0.hostKey == hostKey }) ? hostKey : nil
  }

  private var resolvedPairingZoomSourceID: String {
    if activePairingZoomSourceID == SheetTransitionSourceID.nearbyDiscovery {
      return (!nearbyUnpairedHosts.isEmpty && searchText.isEmpty)
        ? SheetTransitionSourceID.nearbyDiscovery
        : SheetTransitionSourceID.addMac
    }
    if filteredHosts.contains(where: { $0.id == activePairingZoomSourceID }) {
      return activePairingZoomSourceID
    }
    return SheetTransitionSourceID.addMac
  }

  private func sessionExitScaleAndAnchor() -> (scale: CGFloat, anchor: UnitPoint) {
    let fallbackScale = reduceMotion ? 1.0 : SessionTransitionPolicy.fallbackScale
    guard !reduceMotion,
          rootStageSize.width > 10,
          rootStageSize.height > 10,
          let hostKey = lastConnectedHeroHostKey ?? transitionController.activeHost?.hostKey ?? session.activeHostKey,
          let cardRect = hostCardRects[hostKey],
          cardRect.width > 10,
          cardRect.height > 10
    else {
      return (fallbackScale, .center)
    }
    let scale = min(max(cardRect.width / rootStageSize.width, 0.32), 0.92)
    let anchorX = min(max(cardRect.midX / rootStageSize.width, 0.08), 0.92)
    let anchorY = min(max(cardRect.midY / rootStageSize.height, 0.08), 0.92)
    return (scale, UnitPoint(x: anchorX, y: anchorY))
  }

  public var body: some View {
    applySheetsAndDialogs(to: applyLifecycleObservers(to: rootStage))
  }

  private var rootStage: some View {
    let overlay = activeOverlayContent
    let blocksBackgroundInput = overlay != nil || confirmingRemoveHost != nil || transitionController.isSessionPresented
    let sessionChromePolicy = SessionSystemChromePolicy.resolve(
      isSessionPresented: transitionController.isSessionPresented,
      isInteractivePairing: session.isInteractivePairingState,
      screenSize: rootStageSize
    )

    return ZStack {
      VeilSurface.pageBackground
        .ignoresSafeArea()

      NavigationStack {
        ScrollView {
          VStack(alignment: .leading, spacing: isRegularWidth ? 18 : 16) {
            if !nearbyUnpairedHosts.isEmpty && searchText.isEmpty {
              nearbyDiscoveryBanner
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if let generalError = transitionController.generalError, overlay == nil {
              generalErrorBanner(message: generalError)
            }

            hostCollectionContent
          }
          .padding(.horizontal, isRegularWidth ? 18 : 16)
          .padding(.top, isRegularWidth ? 16 : 12)
          .padding(.bottom, 16)
          .animation(VeilMotion.control, value: nearbyUnpairedHosts.count)
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable {
          await refreshHostsAndProbes()
        }
        .allowsHitTesting(!blocksBackgroundInput)
        .navigationTitle("Veil")
        .navigationBarTitleDisplayMode(isCompactLandscape ? .inline : .large)
        .background(VeilSurface.pageBackground)
        .containerBackground(VeilSurface.pageBackground, for: .navigation)
        .searchable(text: $searchText, prompt: "搜索设备")
        .searchToolbarBehavior(.automatic)
        .toolbar {
          ToolbarItem(placement: .topBarLeading) {
            Button {
              HapticFeedback.shared.impact(.light)
              withAnimation(VeilMotion.emphasis) {
                isWallModeActive.toggle()
              }
            } label: {
              Image(systemName: isWallModeActive ? "rectangle.grid.3x2.fill" : "rectangle.grid.3x2")
                .contentTransition(.symbolEffect(.replace))
            }
            .accessibilityLabel(isWallModeActive ? "退出多机总览墙" : "多机总览墙")
            .accessibilityIdentifier("multiHostWallToggleButton")
          }

          SettingsToolbarItem(
            sourceID: SheetTransitionSourceID.settings,
            namespace: sheetTransitionNamespace
          ) {
            HapticFeedback.shared.impact(.light)
            activeSheet = .settings
          }

          ToolbarItem(placement: .bottomBar) {
            Button {
              HapticFeedback.shared.impact(.light)
              withAnimation(VeilMotion.emphasis) {
                if isWallModeActive {
                  isWallModeActive = false
                } else if isPadDevice {
                  regularGridMode.toggle()
                } else {
                  compactGridMode.toggle()
                }
              }
            } label: {
              Image(systemName: isGridActive ? "square.grid.2x2" : "rectangle.grid.1x2")
                .contentTransition(.symbolEffect(.replace))
            }
            .accessibilityLabel(isGridActive ? "切换为列表视图" : "切换为网格视图")
            .accessibilityIdentifier("layoutToggleButton")
          }

          ToolbarSpacer(.fixed, placement: .bottomBar)

          DefaultToolbarItem(kind: .search, placement: .bottomBar)

          ToolbarSpacer(.fixed, placement: .bottomBar)

          AddHostToolbarItem(
            sourceID: SheetTransitionSourceID.addMac,
            namespace: sheetTransitionNamespace
          ) {
            HapticFeedback.shared.impact(.light)
            activeSheet = .addMac()
          }
        }
        .toolbarVisibility(blocksBackgroundInput ? .hidden : .visible, for: .bottomBar)
        .sheet(item: $activeSheet) { sheet in
          sheetContent(for: sheet)
        }
        .sheet(
          isPresented: Binding(
            get: { transitionController.isPairingSheetPresented },
            set: { presented in
              if !presented && transitionController.isPairingSheetPresented {
                transitionController.cancel(session: session)
              }
            }
          )
        ) {
          PairingSheetView(session: session)
            .veilLiquidGlassSheetDetents(
              [.fraction(0.68), .large],
              enabled: !useRegularSheetLayout && !isCompactLandscape
            )
            .modifier(
              AdaptiveSheetPresentationSizing(
                useRegularFitted: useRegularSheetLayout,
                isCompactLandscape: isCompactLandscape
              )
            )
            .interactiveDismissDisabled(true)
            .navigationTransition(.zoom(sourceID: resolvedPairingZoomSourceID, in: sheetTransitionNamespace))
        }
      }
      .allowsHitTesting(!blocksBackgroundInput)
      .accessibilityHidden(blocksBackgroundInput)

      if let overlay {
        let scrimOpacity: Double = switch overlay {
        case .active(_, let phase):
          (phase.isPreparing || phase.isUnlocking || phase.isZooming) ? 0.36 : 0.24
        case .failed:
          0.26
        }

        Color.black
          .opacity(scrimOpacity)
          .ignoresSafeArea()
          .contentShape(Rectangle())
          .onTapGesture {
            if case .failed = overlay {
              transitionController.dismissFailureOverlay()
            } else if case .active(_, let phase) = overlay, phase.isUnlocking {
              dismissUnlockKeyboardTrigger &+= 1
              resignSearchKeyboardIfNeeded()
            }
          }
          .transition(.opacity)
          .zIndex(10)

        connectionOverlayForeground(overlay)
          .ignoresSafeArea()
          .transition(liftedHeroHostKey != nil ? .opacity : .move(edge: .bottom).combined(with: .opacity))
          .zIndex(11)
      }

      if let target = confirmingRemoveHost, overlay == nil, !transitionController.isSessionPresented {
        VeilBottomCardModalOverlay(
          isDark: systemColorScheme == .dark,
          accessibilityIdentifier: "removeHostConfirmBottomCard",
          onDismissBackdrop: {
            withAnimation(VeilMotion.emphasis) {
              confirmingRemoveHost = nil
            }
          }
        ) { isCompactLandscapeCard in
          VeilActionBottomCardContent(
            symbolName: "trash",
            symbolTint: VeilSurface.errorRed,
            title: "移除「\(target.displayName)」？",
            message: "移除后将清除本地配对信息，下次连接需要重新配对。",
            actions: [
              VeilBottomCardAction(
                title: "移除设备",
                role: .destructive,
                accessibilityIdentifier: "confirmRemoveHostButton"
              ) {
                let toRemove = target
                withAnimation(VeilMotion.emphasis) {
                  confirmingRemoveHost = nil
                }
                removeHost(toRemove)
              },
              VeilBottomCardAction(
                title: "取消",
                role: .cancel,
                accessibilityIdentifier: "cancelRemoveHostButton"
              ) {
                withAnimation(VeilMotion.emphasis) {
                  confirmingRemoveHost = nil
                }
              },
            ],
            isDark: systemColorScheme == .dark,
            isCompactLandscape: isCompactLandscapeCard
          )
        }
        .zIndex(12)
      }

      if transitionController.isSessionPresented {
        let exitTransform = sessionExitScaleAndAnchor()
        SessionContainerView(
          session: session,
          settings: settings,
          trustedStore: trustedStore,
          identity: identity,
          initialPreviewImage: activePreviewImageForSession,
          isSessionPresented: transitionController.isSessionPresented,
          onPrepareDisconnectCollapse: { snapshotImage, sourceRectInWindow in
            let resolvedKey = session.activeHostKey ?? lastConnectedHeroHostKey ?? transitionController.activeHost?.hostKey ?? ""
            let resolvedName = session.hostInfo?.computerName
              ?? hosts.first(where: { $0.hostKey == resolvedKey })?.displayName
              ?? "Mac"
            let validSource: CGRect = if let rect = sourceRectInWindow, rect.width > 10, rect.height > 10 {
              rect
            } else {
              CGRect(origin: .zero, size: rootStageSize)
            }
            let usableSnapshot = snapshotImage.flatMap { TrustedHostStore.isBlankOrBlackPreview($0) ? nil : $0 }
            transitionController.beginDisconnectCollapse(
              hostKey: resolvedKey,
              hostName: resolvedName,
              snapshotImage: usableSnapshot ?? activePreviewImageForSession,
              sourceRect: validSource
            )
          }
        )
        .ignoresSafeArea(.container, edges: .all)
        .transition(
          .asymmetric(
            insertion: .opacity.combined(
              with: .scale(scale: reduceMotion ? 1.0 : SessionTransitionPolicy.fallbackScale)
            ),
            removal: transitionController.collapseContext != nil
              ? .identity
              : .opacity.combined(
                  with: .scale(scale: exitTransform.scale, anchor: exitTransform.anchor)
                )
          )
        )
        .zIndex(20)
      }

      if let collapse = transitionController.collapseContext {
        let target = resolvedCollapseTargetRect(for: collapse.hostKey)
        SessionDisconnectCollapseOverlay(
          collapse: collapse,
          targetRect: target?.rect,
          targetCornerRadius: target?.cornerRadius ?? 18,
          stageSize: rootStageSize,
          reduceMotion: reduceMotion
        ) {
          transitionController.finishDisconnectCollapse(id: collapse.id)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .zIndex(25)
      }
    }
    .coordinateSpace(name: "hostRootStageSpace")
    .onGeometryChange(for: CGSize.self) { proxy in
      proxy.size
    } action: { newSize in
      if newSize.width > 10, newSize.height > 10 {
        rootStageSize = newSize
      }
    }
    .onAppear {
      HapticFeedback.shared.prepare()
    }
    .background(SystemColorSchemeObserverView(colorScheme: $systemColorScheme))
    .animation(VeilMotion.emphasis, value: transitionController.overlayPhase)
    .animation(VeilMotion.emphasis, value: transitionController.failedContext != nil)
    .animation(VeilMotion.emphasis, value: confirmingRemoveHost != nil)
    .preferredColorScheme(transitionController.isSessionPresented ? .dark : nil)
    .statusBarHidden(sessionChromePolicy.hidesStatusBar)
    .persistentSystemOverlays(sessionChromePolicy.autoHidesHomeIndicator ? .hidden : .automatic)
  }

  @ViewBuilder
  private var hostCollectionContent: some View {
    if hosts.isEmpty {
      emptyStateCard
    } else if filteredHosts.isEmpty {
      ContentUnavailableView.search(text: searchText)
        .padding(.top, 40)
    } else if isWallModeActive {
      MultiHostWallView(
        items: wallTileItems,
        isRegularWidth: isRegularWidth,
        isLandscape: isLandscapeLayout,
        isPollingActive: shouldPollMultiHostWall,
        isRefreshing: isProbingAll,
        lastRefreshedAt: lastWallRefreshAt,
        liftedHeroHostKey: liftedHeroHostKey,
        heroNamespace: hostHeroNamespace,
        sheetTransitionNamespace: sheetTransitionNamespace,
        onSelectHost: { host in
          startHostConnection(host)
        },
        onManualRefresh: {
          await refreshHostsAndProbes()
        },
        onPollTick: {
          await probeAllHosts(force: true, timeoutSeconds: 2.5)
        },
        onCardRectChanged: { hostKey, rect in
          hostCardRects[hostKey] = rect
        },
        onThumbRectChanged: { hostKey, rect in
          hostThumbRects[hostKey] = rect
        }
      ) { host in
        hostActionMenuItems(for: host)
      }
      .transition(.opacity)
    } else {
      let gridSpacing: CGFloat = useRegularSheetLayout ? 18 : 12
      let columns: [GridItem] = if useRegularSheetLayout {
        isGridActive
          ? [GridItem(.adaptive(minimum: 220, maximum: 300), spacing: gridSpacing)]
          : [GridItem(.adaptive(minimum: 340, maximum: 460), spacing: gridSpacing)]
      } else if isLandscapeLayout {
        isGridActive
          ? [GridItem(.adaptive(minimum: 195, maximum: 265), spacing: gridSpacing)]
          : [GridItem(.adaptive(minimum: 310, maximum: 440), spacing: gridSpacing)]
      } else {
        isGridActive
          ? [GridItem(.flexible(), spacing: gridSpacing), GridItem(.flexible(), spacing: gridSpacing)]
          : [GridItem(.flexible(), spacing: gridSpacing)]
      }

      LazyVGrid(columns: columns, spacing: gridSpacing) {
        ForEach(filteredHosts) { host in
          unifiedHostCard(host, isGrid: isGridActive)
            .id(host.id)
        }
      }
      .animation(VeilMotion.emphasis, value: isGridActive)
    }
  }

  private func applyLifecycleObservers<Content: View>(to content: Content) -> some View {
    applySessionAndHostObservers(to: applyOverlayObservers(to: content))
  }

  private func applyOverlayObservers<Content: View>(to content: Content) -> some View {
    content
      .onChange(of: transitionController.overlayPhase) { _, newPhase in
        if !newPhase.isZooming {
          isZoomScrimExpanded = false
        }
        if !newPhase.isUnlocking {
          keyboardObserver.reset()
        }
        if newPhase == .idle && transitionController.failedContext == nil {
          lastNonEmptyRouteText = nil
        }
      }
      .onChange(of: transitionController.failedContext == nil) { _, nowNil in
        if nowNil && transitionController.overlayPhase == .idle {
          lastNonEmptyRouteText = nil
        }
      }
      .onChange(of: transitionController.isSessionPresented) { _, presented in
        if presented {
          browser.stop()
        } else if !useFixtures, scenePhase == .active, activeSheet == nil {
          browser.start()
        }
      }
      .onChange(of: activeSheet) { _, newSheet in
        if newSheet == nil, !useFixtures, !transitionController.isSessionPresented, scenePhase == .active {
          browser.start()
        }
      }
  }

  private func applySessionAndHostObservers<Content: View>(to content: Content) -> some View {
    content
      .onChange(of: hosts.count) { _, newCount in
        if newCount == 0 && !searchText.isEmpty {
          searchText = ""
        }
      }
      .onChange(of: scenePhase) { _, newPhase in
        handleScenePhaseChange(newPhase)
      }
      .onChange(of: session.state) { _, newState in
        transitionController.handleExternalSessionStateChange(newState, session: session)
        if case .idle = newState {
          reloadSavedHosts()
          Task { await probeAllHosts(force: false) }
        }
      }
      .onChange(of: settings.clipboardSyncEnabled) { _, enabled in
        session.setClipboardSyncEnabled(enabled)
      }
      .task {
        session.setClipboardSyncEnabled(settings.clipboardSyncEnabled)
        await handleInitialLoad()
      }
  }

  private func applySheetsAndDialogs<Content: View>(to content: Content) -> some View {
    content
      #if DEBUG
      .onReceive(NotificationCenter.default.publisher(for: .veilDebugCommand)) { note in
        guard ProcessInfo.processInfo.arguments.contains("-ui-test-hooks"),
              let cmd = note.object as? String
        else { return }
        handleDebugCommand(cmd)
      }
      #endif
  }

  private func handleScenePhaseChange(_ newPhase: ScenePhase) {
    switch newPhase {
    case .active:
      guard !transitionController.isSessionPresented,
            activeOverlayContent == nil,
            !transitionController.isPairingSheetPresented
      else { return }
      if !useFixtures && activeSheet == nil {
        browser.start()
      }
      Task { await probeAllHosts(force: false) }
    case .inactive, .background:
      if activeSheet == nil {
        browser.stop()
      }
    @unknown default:
      break
    }
  }

  private func handleInitialLoad() async {
    reloadSavedHosts()
    if !useFixtures && !transitionController.isSessionPresented {
      browser.start()
    }
    if !didApplyLaunchSheet && (openAddOnLaunch || openSettingsOnLaunch || prefillHost != nil) {
      didApplyLaunchSheet = true
      try? await Task.sleep(for: .milliseconds(500))
      if openAddOnLaunch {
        activeSheet = .addMac()
      } else if openSettingsOnLaunch {
        activeSheet = .settings
      } else if let prefillHost, !hosts.contains(where: { $0.addresses.contains(where: { $0.host == prefillHost }) }) {
        activeSheet = .addMac(initialHosts: [prefillHost], initialPort: prefillPort)
      }
    }
    async let cloudflareRefresh: Void = {
      guard !useFixtures else { return }
      await cloudflareService.refreshHostsIfNeeded()
    }()
    await probeAllHosts(force: true)
    _ = await cloudflareRefresh
  }

  @ViewBuilder
  private func sheetContent(for sheet: ActiveSheet) -> some View {
    switch sheet {
    case .addMac(let initialHosts, let initialPort, let initialEndpoints, let initialName):
      AddHostSheetView(
        identity: identity.identity,
        browser: browser,
        prober: prober,
        tailnetService: tailnetService,
        cloudflareService: cloudflareService,
        savedHostKeys: Set(hosts.map(\.hostKey)),
        initialHosts: initialHosts,
        initialPort: initialPort,
        initialEndpoints: initialEndpoints,
        initialName: initialName,
        useFixtures: useFixtures
      ) { endpoints, customName, hostKey in
        connect(to: endpoints, customName: customName, expectedHostKey: hostKey)
      }
      .veilLiquidGlassSheetDetents(
        [.fraction(0.76), .large],
        enabled: !useRegularSheetLayout && !isCompactLandscape
      )
      .modifier(
        AdaptiveSheetPresentationSizing(
          useRegularFitted: useRegularSheetLayout,
          isCompactLandscape: isCompactLandscape
        )
      )
      .navigationTransition(.zoom(sourceID: SheetTransitionSourceID.addMac, in: sheetTransitionNamespace))
    case .editHost(let host, let reconnectOnSave):
      HostEditSheetView(
        host: host,
        globalDefaultMode: settings.interactionMode,
        currentCustomMode: settings.customInteractionMode(for: host.hostKey),
        reconnectOnSave: reconnectOnSave,
        canSaveWithoutAddresses: tailnetService.isEmbeddedRunning || cloudflareService.isSignedIn,
        trustedStore: trustedStore,
        settings: settings,
        onIslandShortcutsChanged: { _ in
          reloadSavedHosts()
        },
        onQualitySettingsChanged: { quality in
          reloadSavedHosts()
          if session.isActiveStreamingSession && session.activeHostKey == host.hostKey {
            session.applyHostQualitySettings(quality)
          }
        }
      ) { customName, addresses, interactionMode, isPinned, shouldReconnect in
        applyHostEdits(
          hostKey: host.hostKey,
          customName: customName,
          addresses: addresses,
          interactionMode: interactionMode,
          isPinned: isPinned,
          shouldReconnect: shouldReconnect
        )
      } onRemove: {
        removeHost(host)
      }
      .veilLiquidGlassSheetDetents(
        [.fraction(0.76), .large],
        enabled: !useRegularSheetLayout && !isCompactLandscape
      )
      .modifier(
        AdaptiveSheetPresentationSizing(
          useRegularFitted: useRegularSheetLayout,
          isCompactLandscape: isCompactLandscape
        )
      )
      .navigationTransition(.zoom(sourceID: host.id, in: sheetTransitionNamespace))
    case .settings:
      SettingsSheetView(
        settings: settings,
        identity: identity,
        trustedCount: hosts.count,
        trustedHosts: sortedHosts,
        tailnetService: tailnetService,
        cloudflareService: cloudflareService
      ) { hostKey, mode in
        try? trustedStore.updateInteractionMode(hostKey: hostKey, mode: mode)
        reloadSavedHosts()
      }
      .veilLiquidGlassSheetDetents([.large], enabled: !useRegularSheetLayout && !isCompactLandscape)
      .modifier(
        AdaptiveSheetPresentationSizing(
          useRegularFitted: useRegularSheetLayout,
          isCompactLandscape: isCompactLandscape
        )
      )
      .navigationTransition(.zoom(sourceID: SheetTransitionSourceID.settings, in: sheetTransitionNamespace))
    }
  }

  #if DEBUG
  private func handleDebugCommand(_ cmd: String) {
    if cmd == "openSettings" {
      activeSheet = .settings
    } else if cmd == "closeSettings" {
      activeSheet = nil
    } else if cmd == "cancelConnect" {
      cancelActiveConnection()
    } else if cmd == "connect", let first = sortedHosts.first ?? trustedStore.all().first {
      startHostConnection(first)
    } else if cmd.hasPrefix("connect:") {
      let raw = String(cmd.dropFirst("connect:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
      let parsedList = raw
        .split(separator: ",")
        .compactMap { EndpointInputParser.parseEndpoint(String($0)) }
      let endpoints = parsedList.isEmpty ? [HostEndpoint(host: "127.0.0.1", port: Relay.defaultPort)] : parsedList
      let matched = (hosts.isEmpty ? trustedStore.all() : hosts).first
      connect(
        to: endpoints,
        customName: matched?.customName,
        expectedHostKey: matched?.hostKey
      )
    } else if cmd == "debugEnterSimulatedSession" {
      session.debugEnterSimulatedStreamingSession(previewImage: M0Fixtures.previewImage(for: "m0fixture-2"))
      transitionController.debugPresentSimulatedSession()
    } else if cmd.hasPrefix("dumpConnectionTiming:") {
      let fn = String(cmd.dropFirst("dumpConnectionTiming:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
      if let summary = transitionController.lastTimingSummary,
         let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
         let data = try? JSONEncoder().encode(summary)
      {
        try? data.write(to: docs.appendingPathComponent(fn.isEmpty ? "connection-timing.json" : fn), options: .atomic)
      }
    }
  }
  #endif


  @ViewBuilder
  private var nearbyDiscoveryBanner: some View {
    if let first = nearbyUnpairedHosts.first {
      HStack(spacing: 10) {
        Image(systemName: "laptopcomputer.and.iphone")
          .font(.system(size: 15, weight: .medium))
          .foregroundStyle(Color.accentColor)

        VStack(alignment: .leading, spacing: 1) {
          Text(
            nearbyUnpairedHosts.count == 1
              ? "附近发现 \(first.displayName)"
              : "附近发现 \(nearbyUnpairedHosts.count) 台未配对 Mac"
          )
          .font(.system(size: 13.5, weight: .semibold))
          .foregroundStyle(.primary)
          .lineLimit(1)

          if nearbyUnpairedHosts.count == 1 {
            Text(first.hostAddress)
              .font(.system(size: 11.5).monospacedDigit())
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }

        Spacer(minLength: 6)

        Button {
          if nearbyUnpairedHosts.count == 1 {
            let endpoint = HostEndpoint(host: first.hostAddress, port: first.port)
            connect(
              to: [endpoint],
              customName: first.displayName,
              expectedHostKey: first.hostKey,
              pairingSourceID: SheetTransitionSourceID.nearbyDiscovery
            )
          } else {
            activeSheet = .addMac()
          }
        } label: {
          Text(nearbyUnpairedHosts.count == 1 ? "配对" : "查看")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.accentColor, in: Capsule())
        }
        .buttonStyle(.veilControl)
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 10)
      .background(VeilSurface.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
      .matchedTransitionSource(id: SheetTransitionSourceID.nearbyDiscovery, in: sheetTransitionNamespace) { source in
        source
          .background(.clear)
          .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
      }
      .accessibilityIdentifier("nearbyDiscoveryBanner")
    }
  }

  private func generalErrorBanner(message: String) -> some View {
    HStack(spacing: 8) {
      Image(systemName: "exclamationmark.circle.fill")
        .font(.system(size: 14))
        .foregroundStyle(VeilSurface.errorRed)
      Text(message)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.primary)
        .lineLimit(2)
      Spacer(minLength: 4)
      Button {
        transitionController.clearGeneralError()
      } label: {
        Image(systemName: "xmark")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(.secondary)
      }
      .buttonStyle(.veilCompactIcon)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .background(VeilSurface.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 14, style: .continuous)
        .stroke(VeilSurface.errorRed.opacity(0.28), lineWidth: 0.75)
    )
    .accessibilityIdentifier("generalConnectionErrorBanner")
  }

  // MARK: - Host Card Status & Variants

  private func isHostConnecting(_ host: TrustedHost) -> Bool {
    if showConnectingPreview && sortedHosts.first?.hostKey == host.hostKey {
      return true
    }
    return transitionController.isCardConnecting(host.hostKey)
  }

  private func isHostOffline(_ host: TrustedHost) -> Bool {
    !isHostOnline(host) && !isHostConnecting(host) && failedHosts.contains(host.hostKey)
  }

  private func cardStatus(for host: TrustedHost) -> (text: String, color: Color) {
    if session.isActiveStreamingSession,
       session.activeHostKey == host.hostKey,
       transitionController.isSessionPresented
    {
      return ("已连接", VeilSurface.onlineGreen)
    }
    if isHostConnecting(host) {
      return ("正在连接…", VeilSurface.onlineGreen)
    }
    if case .trusted(let info) = onlineStatus[host.hostKey], info.locked != nil {
      return ("在线 · 已锁屏", VeilSurface.onlineGreen)
    }
    if onlineStatus[host.hostKey]?.isOnline == true {
      return ("在线", VeilSurface.onlineGreen)
    }
    if hasCloudflareHost(host) {
      return ("Cloudflare 在线", VeilSurface.onlineGreen)
    }
    if hasEmbeddedTailnetPeer(host) {
      return ("Tailscale 就绪", VeilSurface.onlineGreen)
    }
    if failedHosts.contains(host.hostKey) {
      return ("离线", Color(uiColor: .tertiaryLabel))
    }
    return ("未确认", Color(uiColor: .tertiaryLabel))
  }

  @ViewBuilder
  private func cardStatusRowContent(for host: TrustedHost, fontSize: CGFloat, defaultTextColor: Color) -> some View {
    Group {
      if isHostConnecting(host) {
        HStack(spacing: 5) {
          ProgressView()
            .controlSize(.mini)
            .scaleEffect(0.78)
            .frame(width: 12, height: 12)
          Text("正在连接…")
            .font(.system(size: fontSize, weight: .medium))
            .foregroundStyle(defaultTextColor)
            .lineLimit(1)
        }
        .frame(height: 16)
        .accessibilityIdentifier("hostConnectingStatus_\(host.shortKey)")
      } else if let errorText = transitionController.errorText(for: host.hostKey) {
        HStack(spacing: 4) {
          Image(systemName: "exclamationmark.circle.fill")
            .font(.system(size: 11))
            .foregroundStyle(VeilSurface.errorRed)
          Text(errorText)
            .font(.system(size: max(11.5, fontSize - 0.5), weight: .medium))
            .foregroundStyle(VeilSurface.errorRed)
            .lineLimit(1)
            .truncationMode(.tail)
        }
        .frame(height: 16)
        .accessibilityIdentifier("hostCardError_\(host.shortKey)")
      } else {
        let status = cardStatus(for: host)
        HStack(spacing: 5) {
          Circle()
            .fill(status.color)
            .frame(width: 7, height: 7)
          Text(status.text)
            .font(.system(size: fontSize, weight: isHostOnline(host) ? .medium : .regular))
            .foregroundStyle(isHostOffline(host) ? Color(uiColor: .tertiaryLabel) : defaultTextColor)
            .lineLimit(1)
        }
        .frame(height: 16)
      }
    }
    .animation(VeilMotion.control, value: isHostConnecting(host))
    .animation(VeilMotion.control, value: transitionController.errorText(for: host.hostKey))
  }

  private func unifiedHostCard(_ host: TrustedHost, isGrid: Bool) -> some View {
    let offline = isHostOffline(host)
    let isLifted = liftedHeroHostKey == host.hostKey
    let cardCornerRadius: CGFloat = isGrid ? 16 : 18
    let thumbW: CGFloat = useRegularSheetLayout ? 129 : 112
    let thumbH: CGFloat = useRegularSheetLayout ? 81 : thumbW * 0.58
    let cardLayout = isGrid
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
      : AnyLayout(HStackLayout(alignment: .center, spacing: 12))

    return ZStack(alignment: isGrid ? .bottomTrailing : .trailing) {
      Button {
        startHostConnection(host)
      } label: {
        cardLayout {
          let thumbBox = Color.clear
            .aspectRatio(isGrid ? (16.0 / 10.0) : (thumbW / thumbH), contentMode: .fit)
            .frame(width: isGrid ? nil : thumbW, height: isGrid ? nil : thumbH)
            .overlay {
              if !isLifted {
                thumbnailContent(for: host, darkTheme: false)
                  .opacity(offline ? 0.68 : 1.0)
                  .clipped()
              }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .clipped()
            .overlay(
              RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(VeilSurface.hairlineBorder, lineWidth: 0.5)
            )
            .onGeometryChange(for: CGRect.self) { proxy in
              proxy.frame(in: .named("hostRootStageSpace"))
            } action: { rect in
              if rect.width > 10, rect.height > 10 {
                hostThumbRects[host.hostKey] = rect
              }
            }

          if isLifted {
            thumbBox
              .opacity(0.28)
          } else {
            thumbBox
              .matchedGeometryEffect(id: "heroThumb_\(host.hostKey)", in: hostHeroNamespace)
          }

          VStack(alignment: .leading, spacing: isGrid ? 6 : 3) {
            HStack(spacing: isGrid ? 4 : 5) {
              let hostTitleView = Text(host.displayName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(offline ? Color.secondary : Color.primary)
                .lineLimit(1)
                .opacity(isLifted ? 0 : 1)

              if isLifted {
                hostTitleView
              } else {
                hostTitleView
                  .matchedGeometryEffect(
                    id: "heroTitle_\(host.hostKey)",
                    in: hostHeroNamespace,
                    properties: .position
                  )
              }

              if host.isPinned {
                Image(systemName: "pin.fill")
                  .font(.system(size: isGrid ? 10 : 10.5, weight: .semibold))
                  .foregroundStyle(Color.accentColor.opacity(0.85))
                  .opacity(isLifted ? 0.28 : 1.0)
              }
            }

            cardStatusRowContent(
              for: host,
              fontSize: isGrid ? 12 : 12.5,
              defaultTextColor: .secondary
            )
            .opacity(isLifted ? 0.28 : 1.0)
            .padding(.trailing, isGrid ? 30 : 0)
            .padding(.bottom, isGrid ? 3 : 0)

            if !isGrid {
              Text(hostAddressSubtitle(for: host))
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(Color(uiColor: .tertiaryLabel))
                .lineLimit(1)
                .opacity(isLifted ? 0.28 : 1.0)
                .transition(.opacity)
            }
          }
          .padding(.horizontal, isGrid ? 2 : 0)
          .padding(.trailing, isGrid ? 0 : 36)
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.veilCard)
      .accessibilityIdentifier("hostCard_\(host.shortKey)")

      hostMoreMenu(
        for: host,
        width: isGrid ? 26 : 32,
        height: isGrid ? 22 : 32
      )
      .opacity(isLifted ? 0.28 : 1.0)
      .padding(.trailing, isGrid ? 2 : 0)
    }
    .padding(isGrid ? 8.5 : 10)
    .background {
      let cardShape = RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
      if isLifted {
        cardShape.fill(VeilSurface.cardBackground.opacity(0.28))
      } else {
        cardShape
          .fill(VeilSurface.cardBackground)
          .matchedGeometryEffect(id: "heroCardSurface_\(host.hostKey)", in: hostHeroNamespace)
      }
    }
    .shadow(color: .black.opacity(isLifted ? 0.01 : 0.04), radius: 6, y: 2)
    .onGeometryChange(for: CGRect.self) { proxy in
      proxy.frame(in: .named("hostRootStageSpace"))
    } action: { rect in
      if rect.width > 10, rect.height > 10 {
        hostCardRects[host.hostKey] = rect
      }
    }
    .contextMenu {
      hostActionMenuItems(for: host)
    }
    .matchedTransitionSource(id: host.id, in: sheetTransitionNamespace) { source in
      source
        .background(.clear)
        .clipShape(RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous))
    }
  }

  private func hostMoreMenu(for host: TrustedHost, width: CGFloat, height: CGFloat) -> some View {
    Menu {
      hostActionMenuItems(for: host)
    } label: {
      Image(systemName: "ellipsis")
        .font(.system(size: 14, weight: .semibold))
        .foregroundStyle(.secondary)
        .frame(width: width, height: height)
        .contentShape(Rectangle())
    }
    .buttonStyle(.veilCompactIcon)
    .accessibilityIdentifier("hostMoreMenu_\(host.shortKey)")
  }

  @ViewBuilder
  private func hostActionMenuItems(for host: TrustedHost) -> some View {
    Button {
      startHostConnection(host)
    } label: {
      Label("连接", systemImage: "play.display")
    }

    Button {
      togglePinned(host)
    } label: {
      Label(
        host.isPinned ? "取消置顶" : "置顶",
        systemImage: host.isPinned ? "pin.slash" : "pin"
      )
    }

    Button {
      activeSheet = .editHost(host: host, reconnectOnSave: false)
    } label: {
      Label("编辑设备…", systemImage: "slider.horizontal.3")
    }

    Button {
      transitionController.clearError(for: host.hostKey)
      Task { await probeSingleHost(host) }
    } label: {
      Label("立即刷新状态", systemImage: "arrow.clockwise")
    }

    Menu {
      Button {
        settings.clearCustomInteractionMode(for: host.hostKey)
        try? trustedStore.updateInteractionMode(hostKey: host.hostKey, mode: nil)
        reloadSavedHosts()
      } label: {
        if settings.customInteractionMode(for: host.hostKey) == nil {
          Label("跟随默认（\(settings.interactionMode.shortTitle)）", systemImage: "checkmark")
        } else {
          Text("跟随默认（\(settings.interactionMode.shortTitle)）")
        }
      }

      ForEach(InteractionMode.allCases) { mode in
        Button {
          settings.setInteractionMode(mode, for: host.hostKey)
          try? trustedStore.updateInteractionMode(hostKey: host.hostKey, mode: mode)
          reloadSavedHosts()
        } label: {
          if settings.interactionMode(for: host.hostKey) == mode && settings.customInteractionMode(for: host.hostKey) != nil {
            Label(mode.title, systemImage: "checkmark")
          } else {
            Text(mode.title)
          }
        }
      }
    } label: {
      Label("操作方式", systemImage: "hand.point.up.left")
    }

    Divider()

    Button(role: .destructive) {
      confirmingRemoveHost = host
    } label: {
      Label("移除设备", systemImage: "trash")
    }
  }

  @ViewBuilder
  private func thumbnailContent(for host: TrustedHost, darkTheme: Bool) -> some View {
    if let preview = previewImages[host.hostKey] {
      Image(uiImage: preview)
        .resizable()
        .scaledToFill()
    } else {
      let isLocked: Bool = if case .trusted(let info) = onlineStatus[host.hostKey], info.locked != nil {
        true
      } else {
        false
      }
      let online = isHostOnline(host)
      let offline = isHostOffline(host)

      ZStack {
        LinearGradient(
          colors: [
            Color(red: 38 / 255, green: 42 / 255, blue: 52 / 255),
            Color(red: 22 / 255, green: 24 / 255, blue: 32 / 255),
          ],
          startPoint: .topLeading,
          endPoint: .bottomTrailing
        )

        LinearGradient(
          colors: [
            Color.white.opacity(0.06),
            Color.clear,
          ],
          startPoint: .topLeading,
          endPoint: .bottomTrailing
        )

        VStack(spacing: 5) {
          Image(systemName: "desktopcomputer")
            .font(.system(size: darkTheme ? 24 : 20, weight: .medium))
            .foregroundStyle(Color.white.opacity(0.62))

          if isLocked {
            HStack(spacing: 3) {
              Image(systemName: "lock.fill")
                .font(.system(size: 8.5, weight: .semibold))
              Text("已锁屏")
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
            }
            .foregroundStyle(Color.white.opacity(0.68))
          } else if online {
            HStack(spacing: 4) {
              Circle()
                .fill(VeilSurface.onlineGreen)
                .frame(width: 5, height: 5)
              Text("在线")
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
            }
            .foregroundStyle(Color.white.opacity(0.68))
          } else {
            HStack(spacing: 4) {
              Circle()
                .fill(Color.white.opacity(0.32))
                .frame(width: 5, height: 5)
              Text(offline ? "离线" : "未确认")
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
            }
            .foregroundStyle(Color.white.opacity(0.48))
          }
        }
        .padding(.horizontal, 6)
      }
    }
  }

  // MARK: - Bottom Connection Card, Lock-Screen Unlock, Failure Recovery & 0.35s Zoom Transition

  @ViewBuilder
  private func connectionOverlayForeground(_ overlay: ConnectionOverlayContent) -> some View {
    GeometryReader { geo in
      let isDark = systemColorScheme == .dark
      let safeAreaBottom = max(geo.safeAreaInsets.bottom, SessionSafeAreaMetrics.currentWindowFallback().bottomInset)
      let isCompactLandscapeCard = VeilBottomCardLayout.isCompactLandscape(
        containerSize: geo.size,
        verticalSizeClass: verticalSizeClass
      )
      let cornerRadius = VeilBottomCardLayout.cornerRadius(
        containerSize: geo.size,
        safeAreaBottom: safeAreaBottom,
        isRegularWidth: isRegularWidth,
        isCompactLandscape: isCompactLandscapeCard
      )
      let horizontalOuterPad = VeilBottomCardLayout.horizontalOuterPadding(
        containerSize: geo.size,
        isRegularWidth: isRegularWidth,
        isCompactLandscape: isCompactLandscapeCard
      )
      let cardMaxWidth = VeilBottomCardLayout.cardMaxWidth(
        containerSize: geo.size,
        isRegularWidth: isRegularWidth,
        isCompactLandscape: isCompactLandscapeCard
      )
      let thumbW: CGFloat = isCompactLandscapeCard ? 112 : 168
      let thumbH: CGFloat = thumbW * (10.0 / 16.0)

      let resolvedHost: TrustedHost = switch overlay {
      case .active(let host, _): host
      case .failed(let ctx): ctx.host
      }

      let activePhase: ConnectionOverlayPhase = switch overlay {
      case .active(_, let phase): phase
      case .failed: .idle
      }

      let isZooming = activePhase.isZooming
      let showUnlockContent = activePhase.isUnlocking && session.lockedUser != nil
      let effectiveIsPreparing = activePhase.isPreparing || activePhase.isUnlocking
      let failedContext: ConnectionTransitionController.FailedConnectionContext? = if case .failed(let ctx) = overlay {
        ctx
      } else {
        nil
      }

      let keyboardHeight = showUnlockContent ? keyboardObserver.keyboardHeight : 0
      let restingBottomOuterPad = VeilBottomCardLayout.bottomOuterPadding(
        keyboardHeight: 0,
        safeAreaBottom: safeAreaBottom
      )
      let bottomOuterPad = VeilBottomCardLayout.bottomOuterPadding(
        keyboardHeight: keyboardHeight,
        safeAreaBottom: safeAreaBottom
      )
      let keyboardLiftOffset = max(0, bottomOuterPad - restingBottomOuterPad)
      let bottomInnerPad = VeilBottomCardLayout.bottomInnerPadding(
        keyboardHeight: keyboardHeight,
        safeAreaBottom: safeAreaBottom,
        isCompactLandscape: isCompactLandscapeCard
      )
      let topInnerPad = VeilBottomCardLayout.topInnerPadding(
        isCompactLandscape: isCompactLandscapeCard,
        keyboardHeight: keyboardHeight
      )
      let matchesGridHero = liftedHeroHostKey == resolvedHost.hostKey
      let heroSurfaceID = "heroCardSurface_\(resolvedHost.hostKey)"
      let heroThumbID = "heroThumb_\(resolvedHost.hostKey)"
      let heroTitleID = "heroTitle_\(resolvedHost.hostKey)"

      let routeDescriptor = ConnectionRouteDescriptor.resolve(
        routeSource: failedContext == nil ? session.routeSource : nil,
        pathKind: failedContext == nil ? session.pathKind : .unknown,
        peerIP: failedContext == nil ? session.activePeerIP : nil,
        endpointHost: failedContext?.endpoints.first?.host ?? session.activeEndpoint?.host ?? session.currentDialingEndpoint?.host,
        fallbackHost: resolvedHost.addresses.first?.host
      )

      let dialingRouteCaption: String? = if failedContext == nil && session.routeSource == nil {
        switch session.dialPhase {
        case .racingDirect(let count, let hasLAN, let hasTS):
          (hasLAN && hasTS) ? "局域网 / Tailscale · \(count) 路并行" : "多地址 · \(count) 路并行"
        case .dialingSingleDirect(let ep):
          ConnectionRouteDescriptor.resolve(peerIP: nil, endpointHost: ep.host, fallbackHost: nil)?.displayText
        case .dialingTailnetRelay:
          "Tailscale 中继"
        case .dialingCloudflare:
          "Cloudflare 中继"
        case .connected(let source, let addr):
          (addr.isEmpty || source == .cloudflareRelay) ? source.displayName : "\(source.displayName) · \(addr)"
        case .idle:
          nil
        }
      } else {
        nil
      }

      ZStack(alignment: .bottom) {
        VStack(spacing: 0) {
          Spacer(minLength: 0)

          VeilBottomCardShell(
            isDark: isDark,
            cornerRadius: cornerRadius,
            maxWidth: cardMaxWidth,
            horizontalOuterPadding: horizontalOuterPad,
            bottomOuterPadding: restingBottomOuterPad,
            keyboardLiftOffset: keyboardLiftOffset,
            topInnerPadding: topInnerPad,
            horizontalInnerPadding: isCompactLandscapeCard ? 18 : 20,
            bottomInnerPadding: bottomInnerPad,
            heroSurfaceID: matchesGridHero ? heroSurfaceID : nil,
            heroNamespace: matchesGridHero ? hostHeroNamespace : nil
          ) {
            if showUnlockContent, let lockedUser = session.lockedUser {
              LockScreenUnlockCardContent(
                session: session,
                user: lockedUser,
                fallbackHostName: resolvedHost.displayName,
                hostKey: resolvedHost.hostKey.hasPrefix("ephemeral-") ? (session.activeHostKey ?? "") : resolvedHost.hostKey,
                isDark: isDark,
                isCompactLandscape: isCompactLandscapeCard,
                isKeyboardVisible: keyboardHeight > 0,
                isActiveContext: activePhase.isUnlocking,
                dismissKeyboardTrigger: dismissUnlockKeyboardTrigger,
                cancelTitle: "取消",
                cancelAccessibilityIdentifier: "cancelConnectionButton",
                heroThumbID: matchesGridHero ? heroThumbID : nil,
                heroTitleID: matchesGridHero ? heroTitleID : nil,
                heroNamespace: matchesGridHero ? hostHeroNamespace : nil,
                morphNamespace: bottomCardMorphNamespace,
                onAvatarFrameChanged: { rect in
                  if rect.width > 10, rect.height > 10 {
                    connectionThumbnailRect = rect
                  }
                }
              ) {
                cancelActiveConnection()
              }
              .transition(.opacity)
            } else {
              ZStack(alignment: .topTrailing) {
                VStack(spacing: 0) {
                  let heroThumbnailBox = Color.clear
                    .frame(width: thumbW, height: thumbH)
                    .overlay {
                      thumbnailContent(for: resolvedHost, darkTheme: isDark)
                        .opacity(failedContext == nil ? 1.0 : 0.72)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                      RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.08), lineWidth: 0.75)
                    )
                    .shadow(color: Color.black.opacity(isDark ? 0.24 : 0.08), radius: 10, y: 4)
                    .opacity(isZooming ? 0 : 1)
                    .onGeometryChange(for: CGRect.self) { proxy in
                      proxy.frame(in: .named("connectionForegroundSpace"))
                    } action: { rect in
                      if rect.width > 10, rect.height > 10 {
                        connectionThumbnailRect = rect
                      }
                    }
                    .accessibilityIdentifier("connectionHeroThumbnail")

                  if matchesGridHero {
                    heroThumbnailBox
                      .matchedGeometryEffect(id: heroThumbID, in: hostHeroNamespace)
                  } else {
                    heroThumbnailBox
                  }

                  let effectiveRouteText: String? = if failedContext != nil {
                    routeDescriptor?.displayText
                  } else if session.routeSource != nil {
                    routeDescriptor?.displayText
                  } else {
                    dialingRouteCaption ?? routeDescriptor?.displayText ?? lastNonEmptyRouteText
                  }
                  if let routeText = effectiveRouteText {
                    Spacer().frame(height: isCompactLandscapeCard ? 6 : 10)

                    Text(routeText)
                      .font(.system(size: isCompactLandscapeCard ? 12 : 12.5, weight: .medium).monospacedDigit())
                      .foregroundStyle(.secondary)
                      .lineLimit(1)
                      .truncationMode(.middle)
                      .accessibilityIdentifier("bottomCardConnectionRoute")
                  }
                  Color.clear
                    .frame(width: 0, height: 0)
                    .onChange(of: routeDescriptor?.displayText) { _, nextRoute in
                      if let nextRoute, !nextRoute.isEmpty {
                        lastNonEmptyRouteText = nextRoute
                      }
                    }

                  Spacer().frame(height: isCompactLandscapeCard ? 8 : 12)

                  let cardTitleView = Text(resolvedHost.displayName)
                    .font(.system(size: isCompactLandscapeCard ? 17 : 19, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .frame(height: isCompactLandscapeCard ? 21 : 24)

                  if matchesGridHero {
                    cardTitleView
                      .matchedGeometryEffect(
                        id: heroTitleID,
                        in: hostHeroNamespace,
                        properties: .position
                      )
                  } else {
                    cardTitleView
                  }

                  Spacer().frame(height: isCompactLandscapeCard ? 5 : 8)

                  if let failed = failedContext {
                    let wakeTargetHost = hosts.first(where: { $0.hostKey == failed.host.hostKey }) ?? failed.host

                    HStack(alignment: .top, spacing: 6) {
                      Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(VeilSurface.errorRed)
                        .padding(.top, 2)
                      Text(failed.message)
                        .font(.system(size: isCompactLandscapeCard ? 13 : 13.5, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.86))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 6)
                    .matchedGeometryEffect(id: "cardStatus", in: bottomCardMorphNamespace, properties: .position)
                    .transition(.opacity)
                    .accessibilityIdentifier("bottomCardConnectionError")

                    Spacer().frame(height: isCompactLandscapeCard ? 12 : 18)

                    VStack(spacing: isCompactLandscapeCard ? 8 : 10) {
                      if wakeTargetHost.hasValidMACAddress {
                        BottomCardWakeAndReconnectButton(
                          host: wakeTargetHost,
                          isDark: isDark,
                          isCompact: isCompactLandscapeCard,
                          store: trustedStore
                        ) {
                          retryFailedConnection(failed)
                        }
                      }

                      HStack(spacing: 10) {
                        Button {
                          openEditForFailedConnection(failed)
                        } label: {
                          Text("修改地址")
                            .font(.system(size: isCompactLandscapeCard ? 14.5 : 15, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity)
                            .frame(height: isCompactLandscapeCard ? 40 : 48)
                            .background(VeilBottomCardPalette.pillFill(isDark: isDark), in: Capsule())
                        }
                        .buttonStyle(.veilControl)
                        .accessibilityIdentifier("editFailedAddressButton")

                        Button {
                          retryFailedConnection(failed)
                        } label: {
                          Text("重试")
                            .font(.system(size: isCompactLandscapeCard ? 14.5 : 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: isCompactLandscapeCard ? 40 : 48)
                            .background(Color.accentColor, in: Capsule())
                        }
                        .buttonStyle(.veilControl)
                        .accessibilityIdentifier("retryFailedConnectionButton")
                      }
                    }
                    .matchedGeometryEffect(id: "cardAction", in: bottomCardMorphNamespace)
                    .transition(.opacity)
                  } else {
                    let reconnectAttemptNumber: Int? = if case .reconnecting(let attempt, _) = session.state {
                      max(1, attempt)
                    } else if session.isAutoReconnecting {
                      1
                    } else {
                      nil
                    }
                    let statusText: String = if let attempt = reconnectAttemptNumber {
                      switch session.dialPhase {
                      case .racingDirect:
                        "正在第 \(attempt) 次并行重连…"
                      case .dialingCloudflare:
                        "正在第 \(attempt) 次经 Cloudflare 重连…"
                      default:
                        "正在第 \(attempt) 次重连…"
                      }
                    } else if effectiveIsPreparing || session.routeSource != nil {
                      session.routeSource?.connectedStatusLabel ?? "正在准备屏幕"
                    } else {
                      switch session.dialPhase {
                      case .racingDirect:
                        "正在并行连接…"
                      case .dialingCloudflare:
                        "正在通过 Cloudflare 连接…"
                      case .dialingTailnetRelay:
                        "正在通过 Tailscale 中继连接…"
                      default:
                        "正在连接…"
                      }
                    }
                    HStack(spacing: 7) {
                      ProgressView()
                        .controlSize(.small)
                      Text(statusText)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                        .contentTransition(.opacity)
                    }
                    .frame(height: 20)
                    .clipped()
                    .animation(VeilMotion.control, value: statusText)
                    .matchedGeometryEffect(id: "cardStatus", in: bottomCardMorphNamespace, properties: .position)
                    .accessibilityIdentifier("bottomCardConnectionStatus")

                    Spacer().frame(height: isCompactLandscapeCard ? 12 : 20)

                    BottomCardCancelButton(
                      title: "取消",
                      isDark: isDark,
                      isCompact: isCompactLandscapeCard
                    ) {
                      cancelActiveConnection()
                    }
                    .matchedGeometryEffect(id: "cardAction", in: bottomCardMorphNamespace)
                    .accessibilityIdentifier("cancelConnectionButton")
                  }
                }
                .frame(maxWidth: .infinity)

                if failedContext != nil {
                  Button {
                    transitionController.dismissFailureOverlay()
                  } label: {
                    Image(systemName: "xmark")
                      .font(.system(size: 12, weight: .bold))
                      .foregroundStyle(.secondary)
                      .frame(width: 28, height: 28)
                      .background(VeilBottomCardPalette.pillFill(isDark: isDark), in: Circle())
                  }
                  .buttonStyle(.veilCompactIcon)
                  .offset(y: -6)
                  .accessibilityLabel("关闭")
                  .accessibilityIdentifier("dismissFailedCardButton")
                }
              }
              .transition(.opacity)
            }
          }
          .opacity(isZooming ? 0 : 1)
          .animation(.smooth(duration: reduceMotion ? 0.06 : 0.12, extraBounce: 0), value: isZooming)
          .animation(VeilMotion.control, value: failedContext != nil)
          .animation(VeilMotion.emphasis, value: showUnlockContent)
          .allowsHitTesting(!isZooming)
          .accessibilityIdentifier("darkConnectionBottomCard")
        }
        .frame(maxWidth: .infinity, alignment: .bottom)

        if isZooming {
          Color.black
            .opacity(isZoomScrimExpanded ? 1.0 : 0.36)
            .ignoresSafeArea()
            .allowsHitTesting(true)
            .onAppear {
              guard !isZoomScrimExpanded else { return }
              let duration = reduceMotion ? 0.10 : SessionTransitionPolicy.zoomTransitionDuration
              DispatchQueue.main.async {
                withAnimation(.smooth(duration: duration, extraBounce: 0)) {
                  isZoomScrimExpanded = true
                }
              }
            }

          let fallbackRect = CGRect(
            x: (geo.size.width - thumbW) * 0.5,
            y: max(0, geo.size.height - bottomOuterPad - 180 - thumbH),
            width: thumbW,
            height: thumbH
          )
          let startRect = (connectionThumbnailRect.width > 10 && connectionThumbnailRect.height > 10)
            ? connectionThumbnailRect
            : fallbackRect
          let targetRect = CGRect(origin: .zero, size: geo.size)
          let targetScaleX = max(1.0, targetRect.width / max(1.0, startRect.width))
          let targetScaleY = max(1.0, targetRect.height / max(1.0, startRect.height))
          let uniformTargetScale = max(targetScaleX, targetScaleY)

          thumbnailContent(for: resolvedHost, darkTheme: isDark)
            .frame(width: startRect.width, height: startRect.height)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .scaleEffect(isZoomScrimExpanded ? uniformTargetScale : 1.0)
            .position(
              x: isZoomScrimExpanded ? targetRect.midX : startRect.midX,
              y: isZoomScrimExpanded ? targetRect.midY : startRect.midY
            )
            .opacity(isZoomScrimExpanded ? 0.0 : 1.0)
            .animation(
              .smooth(
                duration: reduceMotion ? 0.10 : SessionTransitionPolicy.zoomTransitionDuration,
                extraBounce: 0
              ),
              value: isZoomScrimExpanded
            )
            .allowsHitTesting(false)
        }
      }
      .frame(width: geo.size.width, height: geo.size.height, alignment: .bottom)
      .coordinateSpace(name: "connectionForegroundSpace")
    }
  }

  private var emptyStateCard: some View {
    VStack(spacing: 16) {
      Image(systemName: "desktopcomputer")
        .font(.system(size: 40))
        .foregroundStyle(Color.accentColor)

      VStack(spacing: 6) {
        Text("尚未配对 Mac")
          .font(.title3.weight(.semibold))
          .foregroundStyle(.primary)
        Text("添加你的 Mac 后，即可随时随地安全远程操控。")
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
      }

      Button {
        activeSheet = .addMac()
      } label: {
        Label("添加 Mac", systemImage: "plus")
          .font(.system(size: 16, weight: .semibold))
          .foregroundStyle(.white)
          .frame(maxWidth: (isRegularWidth || isLandscapeLayout) ? 260 : .infinity)
          .frame(height: 46)
          .background(Color.accentColor, in: Capsule())
      }
      .buttonStyle(.veilControl)
      .accessibilityIdentifier("emptyAddMacButton")
    }
    .frame(maxWidth: (isRegularWidth || isLandscapeLayout) ? 460 : .infinity)
    .padding(.vertical, 28)
    .padding(.horizontal, 20)
    .background(VeilSurface.cardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    .frame(maxWidth: .infinity)
  }

  // MARK: - Actions

  private func resignSearchKeyboardIfNeeded() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
  }

  private func preferredInitialViewportSize() -> DisplaySize {
    if let externalSize = ExternalDisplayCoordinator.shared.preferredInitialExternalDisplaySize {
      return externalSize
    }
    let geometry = currentScreenGeometry()
    return settings.defaultDisplayPreset.displaySize(screenBounds: geometry.bounds, scale: geometry.scale)
  }

  private func startHostConnection(_ host: TrustedHost) {
    resignSearchKeyboardIfNeeded()
    showConnectingPreview = false
    lastConnectedHeroHostKey = host.hostKey
    activePairingZoomSourceID = host.id
    let viewport = preferredInitialViewportSize()
    transitionController.startConnection(
      host: host,
      viewportSize: viewport,
      adaptiveDataSaver: settings.adaptiveDataSaver,
      session: session,
      qualitySettings: settings.qualitySettings(for: host.hostKey)
    )
  }

  private func retryFailedConnection(_ failed: ConnectionTransitionController.FailedConnectionContext) {
    resignSearchKeyboardIfNeeded()
    showConnectingPreview = false
    let viewport = preferredInitialViewportSize()
    let latestHost = hosts.first(where: { $0.hostKey == failed.host.hostKey }) ?? failed.host
    let endpoints = failed.isEphemeral ? failed.endpoints : latestHost.addresses
    lastConnectedHeroHostKey = latestHost.hostKey
    activePairingZoomSourceID = hosts.contains(where: { $0.hostKey == latestHost.hostKey })
      ? latestHost.id
      : SheetTransitionSourceID.addMac
    transitionController.startConnection(
      host: latestHost,
      endpoints: endpoints,
      viewportSize: viewport,
      adaptiveDataSaver: settings.adaptiveDataSaver,
      session: session,
      qualitySettings: settings.qualitySettings(for: latestHost.hostKey)
    )
  }

  private func openEditForFailedConnection(_ failed: ConnectionTransitionController.FailedConnectionContext) {
    transitionController.dismissFailureOverlay()
    if !failed.isEphemeral, let saved = hosts.first(where: { $0.hostKey == failed.host.hostKey }) {
      activeSheet = .editHost(host: saved, reconnectOnSave: true)
    } else {
      activeSheet = .addMac(
        initialEndpoints: failed.endpoints,
        initialName: failed.host.customName ?? ""
      )
    }
  }

  private func cancelActiveConnection() {
    dismissUnlockKeyboardTrigger &+= 1
    resignSearchKeyboardIfNeeded()
    keyboardObserver.reset()
    showConnectingPreview = false
    transitionController.cancel(session: session)
  }

  private func connect(
    to endpoints: [HostEndpoint],
    customName: String?,
    expectedHostKey: String?,
    pairingSourceID: String = SheetTransitionSourceID.addMac
  ) {
    resignSearchKeyboardIfNeeded()
    showConnectingPreview = false
    let viewport = preferredInitialViewportSize()

    let matchedHost: TrustedHost = if let expectedHostKey,
                                      let existing = hosts.first(where: { $0.hostKey == expectedHostKey })
    {
      existing
    } else if let byAddress = hosts.first(where: { saved in
      saved.addresses.contains(where: { savedAddr in endpoints.contains(savedAddr) })
    }) {
      byAddress
    } else {
      TrustedHost(
        hostKey: expectedHostKey ?? "ephemeral-\(endpoints.first?.displayString ?? "mac")",
        name: customName ?? endpoints.first?.host ?? "Mac",
        customName: customName,
        addresses: endpoints,
        platform: 0
      )
    }

    lastConnectedHeroHostKey = matchedHost.hostKey
    activePairingZoomSourceID = hosts.contains(where: { $0.hostKey == matchedHost.hostKey })
      ? matchedHost.id
      : pairingSourceID

    session.setPreferredAudioProfile(settings.preferredAudioProfile.protocolProfile)
    session.setPreferredAudioDeliveryMode(settings.audioDeliveryMode)
    session.setPreferredMuteHostAudio(settings.muteHostAudio)

    transitionController.startConnection(
      host: matchedHost,
      endpoints: endpoints,
      viewportSize: viewport,
      adaptiveDataSaver: settings.adaptiveDataSaver,
      session: session,
      qualitySettings: settings.qualitySettings(for: matchedHost.hostKey)
    )
  }

  private func togglePinned(_ host: TrustedHost) {
    HapticFeedback.shared.impact(.light)
    try? trustedStore.setPinned(hostKey: host.hostKey, isPinned: !host.isPinned)
    withAnimation(VeilMotion.panel) {
      reloadSavedHosts()
    }
  }

  private func applyHostEdits(
    hostKey: String,
    customName: String?,
    addresses: [HostEndpoint],
    interactionMode: InteractionMode?,
    isPinned: Bool,
    shouldReconnect: Bool
  ) {
    try? trustedStore.rename(hostKey: hostKey, customName: customName)
    try? trustedStore.updateAddresses(hostKey: hostKey, addresses: addresses)
    try? trustedStore.updateInteractionMode(hostKey: hostKey, mode: interactionMode)
    try? trustedStore.setPinned(hostKey: hostKey, isPinned: isPinned)

    if let interactionMode {
      settings.setInteractionMode(interactionMode, for: hostKey)
    } else {
      settings.clearCustomInteractionMode(for: hostKey)
    }

    transitionController.clearError(for: hostKey)
    withAnimation(VeilMotion.panel) {
      reloadSavedHosts()
    }

    if let updated = hosts.first(where: { $0.hostKey == hostKey }) {
      if shouldReconnect {
        startHostConnection(updated)
      } else {
        Task { await probeSingleHost(updated) }
      }
    }
  }

  private func removeHost(_ host: TrustedHost) {
    try? trustedStore.remove(hostKey: host.hostKey)
    settings.clearCustomInteractionMode(for: host.hostKey)
    settings.clearIslandShortcuts(for: host.hostKey)
    settings.clearQualitySettings(for: host.hostKey)
    HostPasswordStore.shared.clearHostData(for: host.hostKey)
    onlineStatus.removeValue(forKey: host.hostKey)
    hostProbeMeta.removeValue(forKey: host.hostKey)
    failedHosts.remove(host.hostKey)
    previewImages.removeValue(forKey: host.hostKey)
    transitionController.clearError(for: host.hostKey)
    withAnimation(VeilMotion.panel) {
      reloadSavedHosts()
    }
  }

  private func reloadSavedHosts() {
    #if DEBUG
    if useFixtures {
      hosts = M0Fixtures.hosts
      for host in hosts {
        previewImages[host.hostKey] = M0Fixtures.previewImage(for: host.hostKey)
      }
      return
    }
    #endif
    let loaded = trustedStore.all()
    hosts = loaded
    settings.hydrateDeviceSettings(from: loaded)
    for host in loaded {
      if previewImages[host.hostKey] == nil,
         let data = trustedStore.loadPreview(for: host.hostKey),
         let img = UIImage(data: data)
      {
        if TrustedHostStore.isBlankOrBlackPreview(img) {
          trustedStore.deletePreview(for: host.hostKey)
        } else {
          previewImages[host.hostKey] = img
        }
      }
    }
  }

  private func refreshHostsAndProbes() async {
    reloadSavedHosts()
    tailnetService.refreshSystemStatus()
    async let cloudflareRefresh: Void = {
      guard !useFixtures else { return }
      await cloudflareService.refreshAll(forceUsage: false)
    }()
    await probeAllHosts(force: true)
    _ = await cloudflareRefresh
  }

  private func probeAllHosts(force: Bool = false, timeoutSeconds: Double = 3.0) async {
    guard !useFixtures else { return }
    if isProbingAll { return }
    if !force, let lastProbeAt, Date().timeIntervalSince(lastProbeAt) < 4.0 {
      return
    }
    let snapshot = hosts
    guard !snapshot.isEmpty else { return }

    isProbingAll = true
    lastProbeAt = Date()
    defer { isProbingAll = false }

    let maxConcurrent = 4
    await withTaskGroup(of: Void.self) { group in
      var iterator = snapshot.makeIterator()
      for _ in 0..<min(maxConcurrent, snapshot.count) {
        if let host = iterator.next() {
          group.addTask {
            await probeSingleHost(host, timeoutSeconds: timeoutSeconds)
          }
        }
      }
      while await group.next() != nil {
        if Task.isCancelled { break }
        if let host = iterator.next() {
          group.addTask {
            await probeSingleHost(host, timeoutSeconds: timeoutSeconds)
          }
        }
      }
    }
    if !Task.isCancelled {
      lastWallRefreshAt = Date()
    }
  }

  private func probeSingleHost(_ host: TrustedHost, timeoutSeconds: Double = 3.0) async {
    guard !Task.isCancelled else { return }
    var candidateEndpoints = host.addresses
    if let bonjourMatch = browser.hosts.first(where: { $0.hostKey == host.hostKey }) {
      candidateEndpoints.append(HostEndpoint(host: bonjourMatch.hostAddress, port: bonjourMatch.port))
    }
    candidateEndpoints.append(contentsOf: cloudflareService.addresses(forKey: host.hostKey))

    let deduplicated = ConnectionAddressClassifier.deduplicateEndpoints(candidateEndpoints)
    let systemTailscaleActive = tailnetService.isSystemTailscaleActive
    let filteredEndpoints = deduplicated.filter { endpoint in
      if TailscaleAddressDetector.isTailnetAddress(endpoint.host) && !systemTailscaleActive {
        return false
      }
      return true
    }

    if let result = try? await prober.probeAll(
      endpoints: filteredEndpoints,
      identity: identity.identity,
      expectedHostKey: host.hostKey,
      fetchPreview: true,
      timeoutSeconds: timeoutSeconds
    ) {
      guard !Task.isCancelled else { return }
      failedHosts.remove(host.hostKey)
      onlineStatus[host.hostKey] = result.status
      hostProbeMeta[host.hostKey] = HostWallProbeMeta(
        endpoint: result.endpoint,
        carrier: result.carrier,
        rttMs: result.rttMs,
        updatedAt: Date()
      )
      if let jpeg = result.previewJPEG,
         let img = UIImage(data: jpeg),
         !TrustedHostStore.isBlankOrBlackPreview(img)
      {
        trustedStore.savePreview(jpeg, for: host.hostKey)
        previewImages[host.hostKey] = img
      }
      return
    }

    guard !Task.isCancelled else { return }
    onlineStatus.removeValue(forKey: host.hostKey)
    hostProbeMeta.removeValue(forKey: host.hostKey)
    if isHostRemoteAvailable(host) {
      failedHosts.remove(host.hostKey)
    } else {
      failedHosts.insert(host.hostKey)
    }
  }

  private func currentScreenGeometry() -> (bounds: CGSize, scale: CGFloat) {
    let appScenes = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .filter { $0.session.role == .windowApplication }
    let scene = appScenes.first(where: { $0.activationState == .foregroundActive }) ?? appScenes.first
    let mainWindows = scene?.windows.filter { !($0 is PassthroughHUDWindow) } ?? []
    let keyWindow = mainWindows.first(where: \.isKeyWindow) ?? mainWindows.first
    let viewBounds = keyWindow?.bounds ?? scene?.screen.bounds ?? CGRect(x: 0, y: 0, width: 402, height: 874)
    let safeFrame = keyWindow?.safeAreaLayoutGuide.layoutFrame ?? CGRect(x: 0, y: 62, width: 402, height: 778)
    let safeBottom = keyWindow?.safeAreaInsets.bottom ?? 34
    let safeInsets = keyWindow?.safeAreaInsets ?? .zero
    let orientation = scene?.interfaceOrientation ?? .unknown
    let cutout = SessionSafeAreaMetrics.effectiveLandscapeCutoutInsets(
      interfaceOrientation: orientation,
      safeAreaLeading: safeInsets.left,
      safeAreaTrailing: safeInsets.right
    )
    let reservedBottom = SessionBottomBarLayout.reservedBottomViewportHeight(
      screenSize: viewBounds.size,
      safeAreaBottom: safeBottom
    )
    let videoFrame = ViewportInputCoordinateMapper.videoContainerFrame(
      in: viewBounds,
      safeAreaLayoutFrame: safeFrame,
      reservedBottomHeight: reservedBottom,
      enforceLandscapeSideMargin: true,
      leadingReservedSideWidth: SessionBottomBarLayout.landscapeSideReservedWidth(forCutoutInset: cutout.leading),
      trailingReservedSideWidth: SessionBottomBarLayout.landscapeTrailingReservedWidth(
        forTrailingCutoutInset: cutout.trailing,
        screenHeight: viewBounds.height
      )
    )
    let effectiveBounds: CGSize = if videoFrame.width > 0, videoFrame.height > 0 {
      videoFrame.size
    } else {
      CGSize(width: 402, height: 723)
    }
    let scale = scene?.screen.scale ?? 3.0
    return (effectiveBounds, scale)
  }

  private func resolvedCollapseTargetRect(for hostKey: String) -> (rect: CGRect, cornerRadius: CGFloat)? {
    guard !hostKey.isEmpty,
          hosts.contains(where: { $0.hostKey == hostKey }),
          rootStageSize.width > 10,
          rootStageSize.height > 10
    else { return nil }
    let stageBounds = CGRect(origin: .zero, size: rootStageSize)
    if let thumb = hostThumbRects[hostKey], thumb.width > 10, thumb.height > 10 {
      let intersection = stageBounds.intersection(thumb)
      if !intersection.isNull,
         (intersection.width * intersection.height) >= (thumb.width * thumb.height * 0.20)
      {
        return (thumb, 10)
      }
    }
    if let card = hostCardRects[hostKey], card.width > 10, card.height > 10 {
      let intersection = stageBounds.intersection(card)
      if !intersection.isNull,
         (intersection.width * intersection.height) >= (card.width * card.height * 0.20)
      {
        return (card, 16)
      }
    }
    return nil
  }
}

private struct SessionDisconnectCollapseOverlay: View {
  let collapse: ConnectionTransitionController.SessionCollapseContext
  let targetRect: CGRect?
  let targetCornerRadius: CGFloat
  let stageSize: CGSize
  let reduceMotion: Bool
  let onComplete: () -> Void

  @State private var animatedRect: CGRect
  @State private var animatedCornerRadius: CGFloat = 0
  @State private var contentOpacity: Double = 1.0
  @State private var scrimOpacity: Double = 0.34
  @State private var didStartAnimation = false

  init(
    collapse: ConnectionTransitionController.SessionCollapseContext,
    targetRect: CGRect?,
    targetCornerRadius: CGFloat,
    stageSize: CGSize,
    reduceMotion: Bool,
    onComplete: @escaping () -> Void
  ) {
    self.collapse = collapse
    self.targetRect = targetRect
    self.targetCornerRadius = targetCornerRadius
    self.stageSize = stageSize
    self.reduceMotion = reduceMotion
    self.onComplete = onComplete
    let initialRect = (collapse.sourceRect.width > 10 && collapse.sourceRect.height > 10)
      ? collapse.sourceRect
      : CGRect(origin: .zero, size: stageSize)
    self._animatedRect = State(initialValue: initialRect)
  }

  var body: some View {
    ZStack(alignment: .topLeading) {
      Color.black
        .opacity(scrimOpacity)
        .ignoresSafeArea()

      Group {
        if let snapshot = collapse.snapshotImage {
          Image(uiImage: snapshot)
            .resizable()
            .scaledToFill()
        } else {
          LinearGradient(
            colors: [
              Color(red: 18 / 255, green: 20 / 255, blue: 26 / 255),
              Color(red: 10 / 255, green: 12 / 255, blue: 16 / 255),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
          )
          .overlay {
            Image(systemName: "desktopcomputer")
              .font(.system(size: 32, weight: .medium))
              .foregroundStyle(Color.white.opacity(0.65))
          }
        }
      }
      .frame(width: max(1, animatedRect.width), height: max(1, animatedRect.height))
      .clipped()
      .clipShape(RoundedRectangle(cornerRadius: animatedCornerRadius, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: animatedCornerRadius, style: .continuous)
          .stroke(Color.white.opacity(0.14 * contentOpacity), lineWidth: 0.75)
      )
      .opacity(contentOpacity)
      .position(x: animatedRect.midX, y: animatedRect.midY)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .onAppear {
      guard !didStartAnimation else { return }
      didStartAnimation = true
      Task { @MainActor in
        let collapseDuration: Double = reduceMotion ? 0.14 : 0.25
        withAnimation(.smooth(duration: collapseDuration, extraBounce: 0)) {
          scrimOpacity = 0
          if let targetRect, !reduceMotion {
            animatedRect = targetRect
            animatedCornerRadius = targetCornerRadius
          } else {
            let fallbackScale: CGFloat = reduceMotion ? 0.98 : 0.90
            let w = animatedRect.width * fallbackScale
            let h = animatedRect.height * fallbackScale
            animatedRect = CGRect(
              x: (stageSize.width - w) * 0.5,
              y: (stageSize.height - h) * 0.5,
              width: w,
              height: h
            )
            animatedCornerRadius = 18
            contentOpacity = 0
          }
        }
        if targetRect != nil && !reduceMotion {
          try? await Task.sleep(for: .milliseconds(185))
          withAnimation(.easeOut(duration: 0.08)) {
            contentOpacity = 0
          }
          try? await Task.sleep(for: .milliseconds(85))
        } else {
          try? await Task.sleep(for: .milliseconds(reduceMotion ? 150 : 260))
        }
        onComplete()
      }
    }
  }
}

private struct SettingsToolbarItem: ToolbarContent {
  let sourceID: String
  let namespace: Namespace.ID
  let action: () -> Void

  var body: some ToolbarContent {
    ToolbarItem(placement: .topBarTrailing) {
      Button(action: action) {
        Image(systemName: "gearshape")
          .frame(width: 34, height: 34)
          .contentShape(Circle())
      }
      .matchedTransitionSource(id: sourceID, in: namespace) { source in
        source
          .background(.clear)
          .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
      }
      .accessibilityLabel("设置")
      .accessibilityIdentifier("settingsButton")
    }
  }
}

private struct AddHostToolbarItem: ToolbarContent {
  let sourceID: String
  let namespace: Namespace.ID
  let action: () -> Void

  var body: some ToolbarContent {
    ToolbarItem(placement: .bottomBar) {
      Button(action: action) {
        Image(systemName: "plus")
          .frame(width: 34, height: 34)
          .contentShape(Circle())
      }
      .matchedTransitionSource(id: sourceID, in: namespace) { source in
        source
          .background(.clear)
          .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
      }
      .accessibilityLabel("添加 Mac")
      .accessibilityIdentifier("addHostButton")
    }
  }
}
