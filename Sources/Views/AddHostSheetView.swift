import PinnaceProtocol
import SwiftUI
import UIKit

private struct AddressDraft: Identifiable, Hashable {
  let id = UUID()
  var host: String
  var port: String
}

/// Streamlined Add Mac sheet with compact LAN scan indicator, auto `ip:port` paste splitting,
/// adaptive light/dark Liquid Glass chrome, and collapsible Veil desktop install help.
public struct AddHostSheetView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.verticalSizeClass) private var verticalSizeClass
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  public let identity: TransportIdentity
  public let browser: BonjourHostBrowser
  public let prober: HostProber
  public let tailnetService: TailnetService
  public let cloudflareService: CloudflareRemoteService
  public let savedHostKeys: Set<String>
  public let useFixtures: Bool
  public let onConnect: ([HostEndpoint], String?, String?) -> Void

  @State private var displayName: String
  @State private var addressDrafts: [AddressDraft]
  @State private var isTesting = false
  @State private var probeFeedback: (text: String, isError: Bool)?
  @State private var showInstallHelp = false
  @State private var copiedDownloadLink = false
  @State private var pulseAnimation = false
  @State private var startedBrowserOnAppear = false

  public init(
    identity: TransportIdentity,
    browser: BonjourHostBrowser,
    prober: HostProber = HostProber(),
    tailnetService: TailnetService = .shared,
    cloudflareService: CloudflareRemoteService = .shared,
    savedHostKeys: Set<String> = [],
    initialHost: String = "",
    initialHosts: [String] = [],
    initialPort: String = "",
    initialEndpoints: [HostEndpoint] = [],
    initialName: String = "",
    useFixtures: Bool = false,
    onConnect: @escaping ([HostEndpoint], String?, String?) -> Void
  ) {
    self.identity = identity
    self.browser = browser
    self.prober = prober
    self.tailnetService = tailnetService
    self.cloudflareService = cloudflareService
    self.savedHostKeys = savedHostKeys
    self.useFixtures = useFixtures
    self._displayName = State(initialValue: initialName)

    if !initialEndpoints.isEmpty {
      let drafts = initialEndpoints.map { endpoint in
        AddressDraft(
          host: endpoint.host,
          port: endpoint.port == Relay.defaultPort ? "" : "\(endpoint.port)"
        )
      }
      self._addressDrafts = State(initialValue: drafts)
    } else {
      let resolvedHosts = !initialHosts.isEmpty
        ? initialHosts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        : [initialHost.trimmingCharacters(in: .whitespacesAndNewlines)]
      let drafts = (resolvedHosts.isEmpty ? [""] : resolvedHosts).map {
        AddressDraft(host: $0, port: initialPort)
      }
      self._addressDrafts = State(initialValue: drafts)
    }

    self.onConnect = onConnect
  }

  private var validEndpoints: [HostEndpoint] {
    var result: [HostEndpoint] = []
    var seen = Set<HostEndpoint>()
    for draft in addressDrafts {
      let host = draft.host.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !host.isEmpty else { continue }
      let port = UInt16(draft.port.trimmingCharacters(in: .whitespacesAndNewlines)) ?? Relay.defaultPort
      let endpoint = HostEndpoint(host: host, port: port)
      if seen.insert(endpoint).inserted {
        result.append(endpoint)
      }
    }
    return result
  }

  private var canConnect: Bool {
    !validEndpoints.isEmpty
  }

  private var isCompactLandscape: Bool {
    verticalSizeClass == .compact
  }

  private var useRegularSheetLayout: Bool {
    UIDevice.current.userInterfaceIdiom == .pad || (horizontalSizeClass == .regular && verticalSizeClass != .compact)
  }

  private var remoteCloudflareHosts: [AccountHost] {
    guard !useFixtures else { return [] }
    return cloudflareService.hosts.filter { !savedHostKeys.contains($0.key) }
  }

  private var remoteTailscalePeers: [TransportTailnetPeer] {
    guard !useFixtures else { return [] }
    return tailnetService.macPeers
  }

  public var body: some View {
    VStack(spacing: 0) {
      headerBar

      ScrollView(showsIndicators: false) {
        VStack(alignment: .leading, spacing: 18) {
          compactDiscoveryBar

          if showInstallHelp {
            installHelpCard
              .transition(.opacity.combined(with: .move(edge: .top)))
          }

          if !browser.hosts.isEmpty && !useFixtures {
            discoveredHostsSection
              .transition(.opacity)
          }

          if !remoteCloudflareHosts.isEmpty {
            cloudflareHostsSection
              .transition(.opacity)
          }

          if !remoteTailscalePeers.isEmpty {
            tailscalePeersSection
              .transition(.opacity)
          }

          manualFormSection
        }
        .padding(.horizontal, 18)
        .padding(.top, 6)
        .padding(.bottom, 28)
        .frame(maxWidth: isCompactLandscape ? 680 : .infinity)
        .frame(maxWidth: .infinity)
      }
    }
    .frame(
      minWidth: useRegularSheetLayout ? 500 : nil,
      idealWidth: useRegularSheetLayout ? 520 : nil,
      minHeight: useRegularSheetLayout ? 520 : nil,
      idealHeight: useRegularSheetLayout ? 580 : nil
    )
    .veilLiquidGlassSheetCanvas()
    .onAppear {
      if !useFixtures && !browser.isSearching {
        startedBrowserOnAppear = true
        browser.start()
      }
    }
    .task {
      if !reduceMotion {
        try? await Task.sleep(for: .milliseconds(180))
        guard !Task.isCancelled else { return }
        withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) {
          pulseAnimation = true
        }
      }
      if !useFixtures {
        await cloudflareService.refreshHostsIfNeeded()
      }
    }
    .onDisappear {
      if startedBrowserOnAppear {
        startedBrowserOnAppear = false
        browser.stop()
      }
    }
  }

  // MARK: - Header

  private var headerBar: some View {
    SystemGlassContainer(spacing: 10) {
      HStack {
        Button {
          dismiss()
        } label: {
          Image(systemName: "xmark")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: 36, height: 36)
            .systemGlassCircle(interactive: true)
        }
        .buttonStyle(.veilCompactIcon)
        .accessibilityLabel("取消")
        .accessibilityIdentifier("cancelAddMacButton")

        Spacer()

        Text("添加 Mac")
          .font(.system(size: 17, weight: .semibold))
          .foregroundStyle(.primary)

        Spacer()

        Button {
          withAnimation(VeilMotion.panel) {
            showInstallHelp.toggle()
          }
        } label: {
          Image(systemName: showInstallHelp ? "xmark" : "questionmark")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(showInstallHelp ? Color.accentColor : .primary)
            .frame(width: 36, height: 36)
            .systemGlassCircle(interactive: true)
        }
        .buttonStyle(.veilCompactIcon)
        .accessibilityLabel("安装帮助")
        .accessibilityIdentifier("addHostHelpButton")
      }
    }
    .padding(.horizontal, 18)
    .padding(.top, isCompactLandscape ? 10 : 14)
    .padding(.bottom, isCompactLandscape ? 6 : 10)
  }

  // MARK: - Compact LAN Discovery Bar

  private var compactDiscoveryBar: some View {
    HStack(spacing: 12) {
      ZStack {
        Circle()
          .fill(Color.accentColor.opacity(0.14))
          .frame(width: 34, height: 34)
          .scaleEffect(pulseAnimation ? 1.12 : 0.94)

        Image(systemName: "dot.radiowaves.left.and.right")
          .font(.system(size: 15, weight: .semibold))
          .foregroundStyle(Color.accentColor)
      }

      VStack(alignment: .leading, spacing: 2) {
        Text(browser.hosts.isEmpty ? "正在搜索局域网内的 Mac…" : "已发现 \(browser.hosts.count) 台附近设备")
          .font(.system(size: 14.5, weight: .medium))
          .foregroundStyle(.primary)
        Text("在 Mac 端打开 Veil 并点击「添加新设备」")
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
      }

      Spacer(minLength: 0)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 11)
    .background(VeilSurface.sheetCardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    .animation(VeilMotion.control, value: browser.hosts.count)
  }

  private var discoveredHostsSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("附近的 Mac")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(spacing: 0) {
        ForEach(Array(browser.hosts.enumerated()), id: \.element.id) { index, item in
          Button {
            dismiss()
            let endpoint = HostEndpoint(host: item.hostAddress, port: item.port)
            onConnect([endpoint], item.displayName, item.hostKey)
          } label: {
            HStack(spacing: 12) {
              Image(systemName: "laptopcomputer")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 28)

              VStack(alignment: .leading, spacing: 2) {
                Text(item.displayName)
                  .font(.system(size: 15.5, weight: .semibold))
                  .foregroundStyle(.primary)
                Text(item.hostAddress)
                  .font(.system(size: 12.5).monospacedDigit())
                  .foregroundStyle(.secondary)
              }

              Spacer()

              Text("连接")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
          }
          .buttonStyle(.veilRow)

          if index + 1 < browser.hosts.count {
            Divider().padding(.leading, 54)
          }
        }
      }
      .background(VeilSurface.sheetCardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
  }

  private var cloudflareHostsSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Cloudflare 账号设备")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(spacing: 0) {
        ForEach(Array(remoteCloudflareHosts.enumerated()), id: \.element.key) { index, item in
          let endpoints = item.addresses.compactMap { EndpointInputParser.parseEndpoint($0) }
          Button {
            dismiss()
            onConnect(endpoints, item.name, item.key)
          } label: {
            HStack(spacing: 12) {
              Image(systemName: "cloud")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 28)

              VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                  .font(.system(size: 15.5, weight: .semibold))
                  .foregroundStyle(.primary)
                Text(item.addresses.isEmpty ? "通过 ICE/TURN 远程信令" : item.addresses.joined(separator: " · "))
                  .font(.system(size: 12.5).monospacedDigit())
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
              }

              Spacer()

              Text("连接")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
          }
          .buttonStyle(.veilRow)

          if index + 1 < remoteCloudflareHosts.count {
            Divider().padding(.leading, 54)
          }
        }
      }
      .background(VeilSurface.sheetCardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
  }

  private var tailscalePeersSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Tailscale 网络设备")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(spacing: 0) {
        ForEach(Array(remoteTailscalePeers.enumerated()), id: \.element.id) { index, peer in
          Button {
            dismiss()
            onConnect([HostEndpoint(host: peer.ip)], peer.name, nil)
          } label: {
            HStack(spacing: 12) {
              Image(systemName: "network")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 28)

              VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                  Text(peer.name)
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(.primary)
                  if peer.sameUser {
                    Text("同账号")
                      .font(.system(size: 10.5, weight: .semibold))
                      .foregroundStyle(VeilSurface.onlineGreen)
                      .padding(.horizontal, 6)
                      .padding(.vertical, 2)
                      .background(VeilSurface.onlineGreen.opacity(0.14), in: Capsule())
                  }
                }
                Text(peer.ip)
                  .font(.system(size: 12.5).monospacedDigit())
                  .foregroundStyle(.secondary)
              }

              Spacer()

              Text("连接")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
          }
          .buttonStyle(.veilRow)

          if index + 1 < remoteTailscalePeers.count {
            Divider().padding(.leading, 54)
          }
        }
      }
      .background(VeilSurface.sheetCardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
  }

  // MARK: - Collapsible Install Help

  private var installHelpCard: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Image(systemName: "desktopcomputer.and.arrow.down")
          .font(.system(size: 15, weight: .semibold))
          .foregroundStyle(Color.accentColor)
        Text("在 Mac 上安装 VeilHost")
          .font(.system(size: 14.5, weight: .semibold))
          .foregroundStyle(.primary)
        Spacer()
      }

      Text("请先在目标 Mac 上安装并运行 Veil 桌面端（VeilHost），保持在同一局域网或 Tailscale 网络下，并打开「添加新设备」获取 6 位配对码。")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)

      HStack(spacing: 10) {
        Button {
          UIPasteboard.general.string = "https://github.com/veil-remote/VeilHost"
          withAnimation(VeilMotion.control) {
            copiedDownloadLink = true
          }
          Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            withAnimation(VeilMotion.control) {
              copiedDownloadLink = false
            }
          }
        } label: {
          Label(copiedDownloadLink ? "已复制下载链接" : "复制 VeilHost 链接", systemImage: copiedDownloadLink ? "checkmark" : "link")
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity)
            .frame(height: 38)
            .background(VeilSurface.sheetSubcardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.veilControl)

        ShareLink(item: URL(string: "https://github.com/veil-remote/VeilHost")!) {
          Label("分享链接", systemImage: "square.and.arrow.up")
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(Color.accentColor)
            .frame(maxWidth: .infinity)
            .frame(height: 38)
            .background(VeilSurface.sheetSubcardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.veilControl)
      }
    }
    .padding(14)
    .background(VeilSurface.sheetCardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
  }

  // MARK: - Manual Form

  private var manualFormSection: some View {
    VStack(alignment: .leading, spacing: 14) {
      // Name card
      HStack {
        Text("名称")
          .font(.system(size: 16))
          .foregroundStyle(.primary)
        Spacer()
        TextField("可选（如 Studio Mac）", text: $displayName)
          .font(.system(size: 16))
          .multilineTextAlignment(.trailing)
          .foregroundStyle(.primary)
          .accessibilityIdentifier("hostNameField")
      }
      .padding(.horizontal, 16)
      .frame(minHeight: 48)
      .background(VeilSurface.sheetCardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))

      // Address header
      HStack(spacing: 8) {
        Text("连接地址")
          .font(.system(size: 13.5, weight: .medium))
          .foregroundStyle(.secondary)
        Spacer()
        Button {
          withAnimation(VeilMotion.control) {
            addressDrafts.append(AddressDraft(host: "", port: ""))
          }
        } label: {
          Label("添加备用地址", systemImage: "plus")
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(Color.accentColor)
        }
        .buttonStyle(.veilControl)
      }
      .padding(.horizontal, 6)

      // Address inputs + Test Connection row
      VStack(spacing: 0) {
        ForEach(Array(addressDrafts.enumerated()), id: \.element.id) { index, _ in
          HStack(spacing: 6) {
            TextField(
              "mac.local 或 192.168.1.20:5988",
              text: hostBinding(at: index)
            )
            .font(.system(size: 16))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)
            .accessibilityIdentifier(index == 0 ? "directHostField" : "extraHostField_\(index)")

            HStack(spacing: 3) {
              Text(":")
                .font(.system(size: 16))
                .foregroundStyle(addressDrafts[index].port.isEmpty ? Color(uiColor: .tertiaryLabel) : .secondary)

              TextField("5988", text: $addressDrafts[index].port)
                .font(.system(size: 16))
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 46, alignment: .trailing)
                .accessibilityIdentifier(index == 0 ? "directPortField" : "extraPortField_\(index)")
            }

            if index > 0 {
              Button(role: .destructive) {
                withAnimation(VeilMotion.control) {
                  _ = addressDrafts.remove(at: index)
                }
              } label: {
                Image(systemName: "minus.circle.fill")
                  .foregroundStyle(VeilSurface.errorRed)
              }
              .buttonStyle(.veilCompactIcon)
            }
          }
          .padding(.horizontal, 16)
          .frame(minHeight: 48)

          Divider()
            .padding(.leading, 16)
        }

        Button {
          guard canConnect && !isTesting else { return }
          runTestConnection()
        } label: {
          HStack(spacing: 8) {
            if isTesting {
              ProgressView()
                .controlSize(.small)
            } else {
              Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(canConnect ? Color.accentColor : Color(uiColor: .tertiaryLabel))
            }
            Text(isTesting ? "正在测试连接…" : "测试连接")
              .font(.system(size: 16))
              .foregroundStyle(canConnect ? Color.primary : Color(uiColor: .tertiaryLabel))
            Spacer()
          }
          .padding(.horizontal, 16)
          .frame(minHeight: 48)
          .contentShape(Rectangle())
        }
        .buttonStyle(.veilRow)
        .disabled(!canConnect || isTesting)
        .accessibilityIdentifier("testConnectionButton")
      }
      .background(VeilSurface.sheetCardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))

      if let probeFeedback {
        Text(probeFeedback.text)
          .font(.footnote)
          .foregroundStyle(probeFeedback.isError ? VeilSurface.errorRed : VeilSurface.onlineGreen)
          .padding(.horizontal, 8)
          .transition(.opacity)
      }

      Button {
        guard canConnect else { return }
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        dismiss()
        onConnect(validEndpoints, trimmedName.isEmpty ? nil : trimmedName, nil)
      } label: {
        Text("添加并连接")
          .font(.system(size: 16, weight: .semibold))
          .frame(maxWidth: .infinity)
          .frame(height: 48)
          .foregroundStyle(canConnect ? Color.white : Color(uiColor: .tertiaryLabel))
          .background(
            canConnect ? Color.accentColor : VeilSurface.sheetCardBackground,
            in: Capsule()
          )
      }
      .buttonStyle(.veilControl)
      .disabled(!canConnect)
      .animation(VeilMotion.control, value: canConnect)
      .accessibilityIdentifier("connectButton")
      .padding(.top, 2)
    }
    .animation(VeilMotion.control, value: probeFeedback?.text)
  }

  private func hostBinding(at index: Int) -> Binding<String> {
    Binding(
      get: {
        guard addressDrafts.indices.contains(index) else { return "" }
        return addressDrafts[index].host
      },
      set: { newValue in
        guard addressDrafts.indices.contains(index) else { return }
        let parsed = EndpointInputParser.splitHostAndPort(newValue)
        if !parsed.port.isEmpty, newValue.contains(":") {
          addressDrafts[index].host = parsed.host
          addressDrafts[index].port = parsed.port
        } else {
          addressDrafts[index].host = newValue
        }
      }
    )
  }

  private func runTestConnection() {
    let endpoints = validEndpoints
    guard !endpoints.isEmpty else { return }
    isTesting = true
    probeFeedback = nil
    Task {
      do {
        let result = try await prober.probeAll(
          endpoints: endpoints,
          identity: identity,
          expectedHostKey: nil
        )
        let rttLabel = result.rttMs > 0 ? " · \(result.rttMs) ms" : ""
        let matchedPrefix = endpoints.count > 1 ? "\(result.endpoint.displayString) · " : ""
        probeFeedback = (
          text: "\(matchedPrefix)\(result.carrier.displayName)\(rttLabel) · \(result.status.summary)",
          isError: false
        )
      } catch {
        probeFeedback = (
          text: "测试失败：\(SessionTransitionPolicy.friendlyConnectionErrorMessage(error.localizedDescription))",
          isError: true
        )
      }
      isTesting = false
    }
  }
}
