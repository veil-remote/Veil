import PinnaceCloudflare
import PinnaceProtocol
import SafariServices
import SwiftUI
import UIKit

// MARK: - Shared Tailscale Channel Presentation

enum TailscaleChannelPresentation {
  struct Summary {
    let headline: String
    let detail: String
    let isReady: Bool
    let isWarning: Bool
    let isError: Bool
    let settingsRowText: String
    let settingsRowIsPositive: Bool
  }

  struct SystemChannelDisplay {
    let statusText: String
    let detailText: String?
    let copyableIP: String?
    let isPositive: Bool
  }

  struct EmbeddedChannelDisplay {
    let statusText: String
    let detailText: String?
    let copyableIP: String?
    let isPositive: Bool
    let isWarning: Bool
    let isError: Bool
  }

  @MainActor
  static func summary(for tailnetService: TailnetService) -> Summary {
    let hasNative = tailnetService.hasNativeSystemTailscaleInterface
    let hasProxy = tailnetService.hasSystemProxyVPNTunnel
    let hasGenericUTun = !tailnetService.systemTunnelSummary.activeUTunInterfaces.isEmpty
    let isEmbeddedConnected = tailnetService.isEmbeddedConnected

    let embeddedProblem: TransportTailnetProblem? = {
      if let problem = tailnetService.problem {
        return problem
      }
      if case .on(let status) = tailnetService.embeddedState {
        return status.problem
      }
      return nil
    }()
    let requiresReauth = embeddedProblem?.requiresReauthentication == true

    if hasNative && isEmbeddedConnected {
      return Summary(
        headline: "双通道就绪（系统直连优先）",
        detail: "系统 Tailscale VPN 与应用内节点均在线；连接竞速会优先走系统直连。",
        isReady: true,
        isWarning: false,
        isError: false,
        settingsRowText: "双通道就绪",
        settingsRowIsPositive: true
      )
    }

    if hasProxy && isEmbeddedConnected {
      return Summary(
        headline: "双通道就绪（Surge 优先）",
        detail: "系统代理 VPN 与应用内节点均就绪；连接竞速会优先经系统代理直连 100.x，应用内节点作兜底。",
        isReady: true,
        isWarning: false,
        isError: false,
        settingsRowText: "双通道就绪",
        settingsRowIsPositive: true
      )
    }

    if hasNative {
      let rowText = tailnetService.systemTailnetIPv4.map { "系统 VPN · \($0)" } ?? "系统 VPN 就绪"
      return Summary(
        headline: "已通过系统 VPN 就绪",
        detail: "当前通过系统原生 Tailscale VPN 接口访问主机配置中的 100.x / *.ts.net 地址。",
        isReady: true,
        isWarning: false,
        isError: false,
        settingsRowText: rowText,
        settingsRowIsPositive: true
      )
    }

    if hasProxy {
      return Summary(
        headline: "已通过 Surge / 系统代理就绪",
        detail: "当前由 Surge / 代理 VPN 接管流量，支持直接访问主机配置中的 100.x / *.ts.net 地址。",
        isReady: true,
        isWarning: false,
        isError: false,
        settingsRowText: "Surge 代理就绪",
        settingsRowIsPositive: true
      )
    }

    if isEmbeddedConnected {
      let rowText: String
      if let ip = tailnetService.embeddedIPv4, !ip.isEmpty {
        rowText = "已连 · \(ip)"
      } else {
        rowText = "应用内就绪"
      }
      return Summary(
        headline: "已通过应用内节点就绪",
        detail: "当前通过 Veil 内置用户态 Tailscale 节点互通，无需安装或开启系统客户端。",
        isReady: true,
        isWarning: false,
        isError: false,
        settingsRowText: rowText,
        settingsRowIsPositive: true
      )
    }

    if hasGenericUTun {
      let ifaces = tailnetService.systemTunnelSummary.activeUTunInterfaces.joined(separator: ", ")
      return Summary(
        headline: "已检测到系统 VPN 隧道",
        detail: "当前检测到活跃隧道接口 \(ifaces)，可直接尝试连接 100.x 地址。",
        isReady: true,
        isWarning: false,
        isError: false,
        settingsRowText: "系统 VPN 隧道",
        settingsRowIsPositive: true
      )
    }

    if requiresReauth {
      return Summary(
        headline: "应用内节点需重新登录",
        detail: "Tailscale 登录授权已过期，请在 Tailscale 设置中重新登录。",
        isReady: false,
        isWarning: true,
        isError: false,
        settingsRowText: "需重新登录",
        settingsRowIsPositive: false
      )
    }

    switch tailnetService.embeddedState {
    case .configuring, .on:
      return Summary(
        headline: "应用内节点连接中…",
        detail: "正在连接 Tailscale 控制面并初始化用户态节点。",
        isReady: false,
        isWarning: false,
        isError: false,
        settingsRowText: "配置中",
        settingsRowIsPositive: false
      )
    case .signingIn:
      return Summary(
        headline: "等待 Tailscale 授权…",
        detail: "请在浏览器完成账号授权登录。",
        isReady: false,
        isWarning: false,
        isError: false,
        settingsRowText: "等待授权",
        settingsRowIsPositive: false
      )
    case .error:
      return Summary(
        headline: "应用内节点异常",
        detail: "请打开 Tailscale 设置查看错误信息或重新登录。",
        isReady: false,
        isWarning: false,
        isError: true,
        settingsRowText: "异常",
        settingsRowIsPositive: false
      )
    case .off:
      return Summary(
        headline: "未启用",
        detail: "当前未检测到系统 Tailscale / 代理 VPN，也未启用应用内节点。",
        isReady: false,
        isWarning: false,
        isError: false,
        settingsRowText: "未启用",
        settingsRowIsPositive: false
      )
    }
  }

  @MainActor
  static func systemChannel(for tailnetService: TailnetService) -> SystemChannelDisplay {
    let tunnelSummary = tailnetService.systemTunnelSummary

    if let ipv4 = tailnetService.systemTailnetIPv4, !ipv4.isEmpty {
      return SystemChannelDisplay(
        statusText: ipv4,
        detailText: "原生 Tailscale VPN 接口",
        copyableIP: ipv4,
        isPositive: true
      )
    }

    if let ipv6 = tailnetService.systemTailnetIPv6, !ipv6.isEmpty {
      return SystemChannelDisplay(
        statusText: ipv6,
        detailText: "原生 Tailscale IPv6 接口",
        copyableIP: ipv6,
        isPositive: true
      )
    }

    if tailnetService.hasSystemProxyVPNTunnel {
      let iface = tunnelSummary.proxyTunnelInterface ?? "utun"
      let detail: String
      if let proxyIP = tunnelSummary.proxyTunnelIPv4, !proxyIP.isEmpty {
        detail = "支持直连 100.x · \(iface) (\(proxyIP))"
      } else {
        detail = "支持直连 100.x · \(iface)"
      }
      return SystemChannelDisplay(
        statusText: "Surge / 系统代理接管",
        detailText: detail,
        copyableIP: nil,
        isPositive: true
      )
    }

    if !tunnelSummary.activeUTunInterfaces.isEmpty {
      let ifaces = tunnelSummary.activeUTunInterfaces.joined(separator: ", ")
      return SystemChannelDisplay(
        statusText: "系统 VPN 隧道",
        detailText: "活跃接口 \(ifaces)（支持直连 100.x）",
        copyableIP: nil,
        isPositive: true
      )
    }

    if tailnetService.isEmbeddedConnected {
      return SystemChannelDisplay(
        statusText: "未使用（当前走应用内节点）",
        detailText: nil,
        copyableIP: nil,
        isPositive: false
      )
    }

    return SystemChannelDisplay(
      statusText: "未启用系统客户端",
      detailText: nil,
      copyableIP: nil,
      isPositive: false
    )
  }

  @MainActor
  static func embeddedChannel(for tailnetService: TailnetService) -> EmbeddedChannelDisplay {
    switch tailnetService.embeddedState {
    case .on(let status):
      let problem = tailnetService.problem ?? status.problem
      if problem?.requiresReauthentication == true {
        return EmbeddedChannelDisplay(
          statusText: "需重新登录",
          detailText: nil,
          copyableIP: nil,
          isPositive: false,
          isWarning: true,
          isError: false
        )
      }
      if status.connected {
        if let ip = tailnetService.embeddedIPv4, !ip.isEmpty {
          return EmbeddedChannelDisplay(
            statusText: ip,
            detailText: "应用内节点在线",
            copyableIP: ip,
            isPositive: true,
            isWarning: false,
            isError: false
          )
        }
        return EmbeddedChannelDisplay(
          statusText: "应用内节点在线",
          detailText: nil,
          copyableIP: nil,
          isPositive: true,
          isWarning: false,
          isError: false
        )
      }
      return EmbeddedChannelDisplay(
        statusText: "正在重连…",
        detailText: nil,
        copyableIP: nil,
        isPositive: false,
        isWarning: false,
        isError: false
      )

    case .configuring:
      return EmbeddedChannelDisplay(
        statusText: "正在连接…",
        detailText: nil,
        copyableIP: nil,
        isPositive: false,
        isWarning: false,
        isError: false
      )

    case .signingIn:
      return EmbeddedChannelDisplay(
        statusText: "等待浏览器授权…",
        detailText: nil,
        copyableIP: nil,
        isPositive: false,
        isWarning: false,
        isError: false
      )

    case .error:
      return EmbeddedChannelDisplay(
        statusText: "连接异常",
        detailText: nil,
        copyableIP: nil,
        isPositive: false,
        isWarning: false,
        isError: true
      )

    case .off:
      let systemReady = tailnetService.isSystemTailscaleActive
        || !tailnetService.systemTunnelSummary.activeUTunInterfaces.isEmpty
      return EmbeddedChannelDisplay(
        statusText: systemReady ? "未启用（当前走系统通道）" : "未启用",
        detailText: nil,
        copyableIP: nil,
        isPositive: false,
        isWarning: false,
        isError: false
      )
    }
  }
}

// MARK: - Tailscale Settings Subpage

struct TailscaleSettingsView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.verticalSizeClass) private var verticalSizeClass

  @Bindable var tailnetService: TailnetService

  private var isCompactLandscape: Bool {
    verticalSizeClass == .compact
  }

  @State private var controlURLDraft: String
  @State private var authKeyDraft: String = ""
  @State private var showAdvancedAuth: Bool = false
  @State private var presentedAuthURL: URL?
  @State private var copiedEmbeddedIP: Bool = false
  @State private var copiedSystemIP: Bool = false

  init(tailnetService: TailnetService) {
    self.tailnetService = tailnetService
    self._controlURLDraft = State(initialValue: tailnetService.savedControlURL)
  }

  var body: some View {
    VStack(spacing: 0) {
      headerBar

      ScrollView(showsIndicators: false) {
        VStack(alignment: .leading, spacing: 20) {
          channelOverviewSection
          systemTailscaleSection
          embeddedTailscaleSection

          if case .on(let status) = tailnetService.embeddedState,
             status.connected || !tailnetService.cachedHostPeerEntries.isEmpty || status.peerCount > 0
          {
            peersSection
          }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 28)
        .frame(maxWidth: isCompactLandscape ? 680 : .infinity)
        .frame(maxWidth: .infinity)
      }
      .veilCrispSheetScrollView()
    }
    .veilSolidGroupedSheetCanvas()
    .toolbar(.hidden, for: .navigationBar)
    .onAppear {
      tailnetService.refreshSystemStatus()
      if let pending = tailnetService.embeddedState.authURL, presentedAuthURL == nil {
        presentedAuthURL = pending
      }
    }
    .onChange(of: tailnetService.embeddedState) { _, newState in
      switch newState {
      case .signingIn(let url, _):
        presentedAuthURL = url
      default:
        presentedAuthURL = nil
      }
    }
    .sheet(item: Binding(
      get: { presentedAuthURL.map { IdentifiableURL(url: $0) } },
      set: { newItem in
        if newItem == nil {
          presentedAuthURL = nil
        }
      }
    )) { item in
      TailscaleSafariView(url: item.url)
        .ignoresSafeArea()
    }
  }

  private var headerBar: some View {
    SystemGlassContainer(spacing: 10) {
      ZStack {
        Text("Tailscale")
          .font(.system(size: 17, weight: .semibold))
          .foregroundStyle(.primary)

        HStack {
          Button {
            dismiss()
          } label: {
            Image(systemName: "chevron.left")
              .font(.system(size: 15, weight: .semibold))
              .foregroundStyle(.primary)
              .frame(width: 36, height: 36)
              .systemGlassCircle(interactive: true)
          }
          .buttonStyle(.veilCompactIcon)
          .accessibilityLabel("返回")

          Spacer()
        }
      }
    }
    .padding(.horizontal, 16)
    .padding(.top, isCompactLandscape ? 10 : 14)
    .padding(.bottom, isCompactLandscape ? 6 : 10)
    .background(VeilSurface.groupedSheetBackground)
  }

  // MARK: - Tailscale Channel Overview Section

  private var channelOverviewSection: some View {
    let summary = TailscaleChannelPresentation.summary(for: tailnetService)
    let dotColor: Color = if summary.isError {
      VeilSurface.errorRed
    } else if summary.isWarning {
      Color.orange
    } else if summary.isReady {
      VeilSurface.onlineGreen
    } else {
      Color.secondary.opacity(0.45)
    }
    let textColor: Color = if summary.isError {
      VeilSurface.errorRed
    } else if summary.isWarning {
      Color.orange
    } else if summary.isReady {
      VeilSurface.onlineGreen
    } else {
      .secondary
    }

    return VStack(alignment: .leading, spacing: 6) {
      Text("通道总览")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 10) {
          Text("Tailscale 通道")
            .font(.system(size: 16))
            .foregroundStyle(.primary)
          Spacer(minLength: 8)
          HStack(spacing: 6) {
            Circle()
              .fill(dotColor)
              .frame(width: 8, height: 8)
            Text(summary.headline)
              .font(.system(size: 14.5, weight: .medium))
              .foregroundStyle(textColor)
              .multilineTextAlignment(.trailing)
          }
        }
        .frame(minHeight: 28)

        Text(summary.detail)
          .font(.system(size: 12.5))
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 12)
      .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
  }

  // MARK: - System Tailscale VPN Section

  private var systemTailscaleSection: some View {
    let tunnelSummary = tailnetService.systemTunnelSummary
    let systemDisplay = TailscaleChannelPresentation.systemChannel(for: tailnetService)
    let isTunnelReady = systemDisplay.isPositive
    let statusBadgeText: String = {
      if tailnetService.hasNativeSystemTailscaleInterface {
        return "已启用（原生 Tailscale）"
      }
      if tailnetService.hasSystemProxyVPNTunnel {
        return "Surge / 系统代理接管（支持直连 100.x）"
      }
      if !tunnelSummary.activeUTunInterfaces.isEmpty {
        return "系统 VPN 隧道（支持直连 100.x）"
      }
      return systemDisplay.statusText
    }()

    return VStack(alignment: .leading, spacing: 6) {
      Text("系统 / Surge 通道")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(spacing: 0) {
        HStack(spacing: 10) {
          Label {
            Text("系统通道状态")
              .font(.system(size: 16))
              .foregroundStyle(.primary)
          } icon: {
            Image(systemName: isTunnelReady ? "checkmark.shield.fill" : "shield")
              .font(.system(size: 16, weight: .medium))
              .foregroundStyle(isTunnelReady ? VeilSurface.onlineGreen : .secondary)
          }
          Spacer(minLength: 8)
          Text(statusBadgeText)
            .font(.system(size: 14, weight: isTunnelReady ? .medium : .regular))
            .foregroundStyle(isTunnelReady ? VeilSurface.onlineGreen : .secondary)
            .multilineTextAlignment(.trailing)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 48)

        if let systemIP = tailnetService.systemTailnetIPv4 {
          Divider().padding(.leading, 16)

          HStack {
            Text("系统接口 IP")
              .font(.system(size: 16))
              .foregroundStyle(.primary)
            Spacer()
            Button {
              UIPasteboard.general.string = systemIP
              withAnimation(VeilMotion.control) {
                copiedSystemIP = true
              }
              Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.5))
                withAnimation(VeilMotion.control) {
                  copiedSystemIP = false
                }
              }
            } label: {
              HStack(spacing: 6) {
                Text(systemIP)
                  .font(.system(size: 14.5).monospacedDigit())
                  .foregroundStyle(.secondary)
                Image(systemName: copiedSystemIP ? "checkmark" : "doc.on.doc")
                  .font(.system(size: 13, weight: .medium))
                  .foregroundStyle(copiedSystemIP ? VeilSurface.onlineGreen : Color.accentColor)
                  .contentTransition(.symbolEffect(.replace))
              }
            }
            .buttonStyle(.veilCompactIcon)
          }
          .padding(.horizontal, 16)
          .frame(minHeight: 48)
        } else if let proxyIP = tunnelSummary.proxyTunnelIPv4 {
          Divider().padding(.leading, 16)

          HStack {
            Text("代理隧道接口")
              .font(.system(size: 16))
              .foregroundStyle(.primary)
            Spacer()
            Text("\(tunnelSummary.proxyTunnelInterface ?? "utun") · \(proxyIP)")
              .font(.system(size: 14.5).monospacedDigit())
              .foregroundStyle(.secondary)
          }
          .padding(.horizontal, 16)
          .frame(minHeight: 48)
        } else if !tunnelSummary.activeUTunInterfaces.isEmpty {
          Divider().padding(.leading, 16)

          HStack {
            Text("活跃隧道接口")
              .font(.system(size: 16))
              .foregroundStyle(.primary)
            Spacer()
            Text(tunnelSummary.activeUTunInterfaces.joined(separator: ", "))
              .font(.system(size: 14.5).monospacedDigit())
              .foregroundStyle(.secondary)
          }
          .padding(.horizontal, 16)
          .frame(minHeight: 48)
        }
      }
      .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

      Text("即使关闭下方内置节点，或通过 Surge 等代理工具（198.18.x.x Fake-IP TUN）接管 Tailscale，Veil 仍会通过系统网络直连主机配置中的 100.x / *.ts.net 地址；系统直连在连接竞速中始终优先于应用内节点。")
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
    }
  }

  // MARK: - Embedded Userspace Tailnet Section

  private var embeddedTailscaleSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("内置 Tailscale 节点")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(spacing: 0) {
        switch tailnetService.embeddedState {
        case .off:
          embeddedOffContent

        case .configuring:
          HStack(spacing: 12) {
            ProgressView()
              .controlSize(.small)
            Text("正在连接 Tailscale 节点…")
              .font(.system(size: 15.5, weight: .medium))
              .foregroundStyle(.primary)
            Spacer()
          }
          .padding(16)

        case .signingIn(let url, _):
          VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
              ProgressView()
                .controlSize(.small)
              Text("等待浏览器完成授权…")
                .font(.system(size: 15.5, weight: .medium))
                .foregroundStyle(.primary)
              Spacer()
            }

            HStack(spacing: 10) {
              Button {
                presentedAuthURL = url
              } label: {
                Text("重新打开授权页")
                  .font(.system(size: 14.5, weight: .semibold))
                  .foregroundStyle(.white)
                  .frame(maxWidth: .infinity)
                  .frame(height: 42)
                  .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
              }
              .buttonStyle(.veilControl)

              Button {
                withAnimation(VeilMotion.control) {
                  tailnetService.cancelSignIn()
                }
              } label: {
                Text("取消")
                  .font(.system(size: 14.5, weight: .medium))
                  .foregroundStyle(.primary)
                  .frame(maxWidth: .infinity)
                  .frame(height: 42)
                  .background(VeilSurface.groupedSheetSubcardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
              }
              .buttonStyle(.veilControl)
            }
          }
          .padding(16)

        case .on(let status):
          embeddedOnContent(status)

        case .error(let message):
          VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 8) {
              Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 15))
                .foregroundStyle(VeilSurface.errorRed)
                .padding(.top, 2)
              Text(message)
                .font(.system(size: 14))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            }

            embeddedOffContentBody(showTopDivider: true)
          }
          .padding(16)
        }
      }
      .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

      Text("无需系统安装 Tailscale App，在 Veil 内运行用户态节点作为直连打洞与 DERP 中继兜底；若已开启系统 Tailscale 或 Surge，连接竞速会自动优先选择系统 P2P 直连路径。")
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
    }
  }

  private var embeddedOffContent: some View {
    embeddedOffContentBody(showTopDivider: false)
      .padding(16)
  }

  @ViewBuilder
  private func embeddedOffContentBody(showTopDivider: Bool) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      if showTopDivider {
        Divider()
      }

      Button {
        tailnetService.signInWithBrowser(controlURL: controlURLDraft)
      } label: {
        Label("登录 Tailscale", systemImage: "person.badge.key.fill")
          .font(.system(size: 15.5, weight: .semibold))
          .foregroundStyle(.white)
          .frame(maxWidth: .infinity)
          .frame(height: 46)
          .background(Color.accentColor, in: Capsule())
      }
      .buttonStyle(.veilControl)
      .accessibilityIdentifier("tailscaleBrowserLoginButton")

      Button {
        withAnimation(VeilMotion.panel) {
          showAdvancedAuth.toggle()
        }
      } label: {
        HStack {
          Text("Auth Key 或自定义服务器（Headscale）")
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(Color.accentColor)
          Spacer()
          Image(systemName: showAdvancedAuth ? "chevron.up" : "chevron.down")
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
      }
      .buttonStyle(.veilRow)

      if showAdvancedAuth {
        VStack(alignment: .leading, spacing: 10) {
          VStack(alignment: .leading, spacing: 4) {
            Text("控制服务器 URL（可选，默认 Tailscale 官方）")
              .font(.system(size: 12))
              .foregroundStyle(.secondary)
            TextField("https://controlplane.tailscale.com", text: $controlURLDraft)
              .font(.system(size: 14.5))
              .textInputAutocapitalization(.never)
              .autocorrectionDisabled()
              .keyboardType(.URL)
              .padding(.horizontal, 12)
              .frame(height: 40)
              .background(VeilSurface.groupedSheetSubcardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
          }

          VStack(alignment: .leading, spacing: 4) {
            Text("Auth Key（可选，留空则使用上方网页登录）")
              .font(.system(size: 12))
              .foregroundStyle(.secondary)
            SecureField("tskey-auth-...", text: $authKeyDraft)
              .font(.system(size: 14.5))
              .textInputAutocapitalization(.never)
              .autocorrectionDisabled()
              .padding(.horizontal, 12)
              .frame(height: 40)
              .background(VeilSurface.groupedSheetSubcardBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
          }

          let trimmedKey = authKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
          Button {
            let keyToUse = trimmedKey
            authKeyDraft = ""
            Task {
              await tailnetService.signInWithAuthKey(keyToUse, controlURL: controlURLDraft)
            }
          } label: {
            Text("使用 Auth Key 登录")
              .font(.system(size: 14.5, weight: .semibold))
              .foregroundStyle(trimmedKey.isEmpty ? Color(uiColor: .tertiaryLabel) : Color.accentColor)
              .frame(maxWidth: .infinity)
              .frame(height: 42)
              .background(VeilSurface.groupedSheetSubcardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
          }
          .buttonStyle(.veilControl)
          .disabled(trimmedKey.isEmpty)
        }
        .transition(.opacity)
      }
    }
  }

  @ViewBuilder
  private func embeddedOnContent(_ status: TransportTailnetStatus) -> some View {
    VStack(spacing: 0) {
      if let problem = tailnetService.problem ?? status.problem {
        VStack(alignment: .leading, spacing: 8) {
          HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
              .font(.system(size: 14.5))
              .foregroundStyle(VeilSurface.errorRed)
              .padding(.top, 2)
            Text(problem.localizedDescription)
              .font(.system(size: 13.5))
              .foregroundStyle(.primary)
              .fixedSize(horizontal: false, vertical: true)
          }

          if problem.requiresReauthentication {
            Button {
              tailnetService.signInWithBrowser(controlURL: controlURLDraft)
            } label: {
              Text("重新登录")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(Color.accentColor, in: Capsule())
            }
            .buttonStyle(.veilControl)
          }
        }
        .padding(16)

        Divider().padding(.leading, 16)
      }

      HStack {
        Text("连接状态")
          .font(.system(size: 16))
          .foregroundStyle(.primary)
        Spacer()
        HStack(spacing: 6) {
          Circle()
            .fill(status.connected ? VeilSurface.onlineGreen : Color.orange)
            .frame(width: 8, height: 8)
          Text(status.connected ? "在线" : "正在重连…")
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(status.connected ? VeilSurface.onlineGreen : .secondary)
        }
      }
      .padding(.horizontal, 16)
      .frame(minHeight: 48)

      if !status.account.isEmpty {
        Divider().padding(.leading, 16)
        HStack {
          Text("账号")
            .font(.system(size: 16))
            .foregroundStyle(.primary)
          Spacer()
          Text(status.account)
            .font(.system(size: 15))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
      }

      if !status.ipv4.isEmpty {
        Divider().padding(.leading, 16)
        HStack {
          Text("节点 IP")
            .font(.system(size: 16))
            .foregroundStyle(.primary)
          Spacer()
          Button {
            UIPasteboard.general.string = status.ipv4
            withAnimation(VeilMotion.control) {
              copiedEmbeddedIP = true
            }
            Task { @MainActor in
              try? await Task.sleep(for: .seconds(1.5))
              withAnimation(VeilMotion.control) {
                copiedEmbeddedIP = false
              }
            }
          } label: {
            HStack(spacing: 6) {
              Text(status.ipv4)
                .font(.system(size: 14.5).monospacedDigit())
                .foregroundStyle(.secondary)
              Image(systemName: copiedEmbeddedIP ? "checkmark" : "doc.on.doc")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(copiedEmbeddedIP ? VeilSurface.onlineGreen : Color.accentColor)
                .contentTransition(.symbolEffect(.replace))
            }
          }
          .buttonStyle(.veilCompactIcon)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
      }

      if let hostname = tailnetService.embeddedHostname {
        Divider().padding(.leading, 16)
        HStack {
          Text("节点名称")
            .font(.system(size: 16))
            .foregroundStyle(.primary)
          Spacer()
          Text(hostname)
            .font(.system(size: 14.5))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
      }

      if let tailnetName = tailnetService.embeddedTailnetName {
        Divider().padding(.leading, 16)
        HStack {
          Text("Tailnet")
            .font(.system(size: 16))
            .foregroundStyle(.primary)
          Spacer()
          Text(tailnetName)
            .font(.system(size: 14.5))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
      }

      Divider().padding(.leading, 16)
      HStack {
        Text("首选 DERP")
          .font(.system(size: 16))
          .foregroundStyle(.primary)
        Spacer()
        Text(tailnetService.preferredDerpDisplay)
          .font(.system(size: 14.5).monospacedDigit())
          .foregroundStyle(tailnetService.isCustomDerpRegionSelected ? Color.orange : .secondary)
      }
      .padding(.horizontal, 16)
      .frame(minHeight: 48)

      if tailnetService.isCustomDerpRegionSelected {
        HStack(alignment: .top, spacing: 8) {
          Image(systemName: "exclamationmark.triangle.fill")
            .font(.system(size: 13))
            .foregroundStyle(Color.orange)
            .padding(.top, 2)
          Text("内置节点自动选择了自定义 DERP (#\(tailnetService.embeddedPreferredDerpID ?? 900))；若自签证书未在 DERPMap 中配置 CertName，内置节点打洞易超时并走慢速中继。")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
      }

      Divider().padding(.leading, 16)
      HStack {
        Text("在线节点数")
          .font(.system(size: 16))
          .foregroundStyle(.primary)
        Spacer()
        Text("\(status.peerCount) 台")
          .font(.system(size: 14.5).monospacedDigit())
          .foregroundStyle(.secondary)
      }
      .padding(.horizontal, 16)
      .frame(minHeight: 48)

      Divider().padding(.leading, 16)

      Button(role: .destructive) {
        Task {
          await tailnetService.signOut()
        }
      } label: {
        HStack {
          Text("退出登录")
            .font(.system(size: 16))
            .foregroundStyle(VeilSurface.errorRed)
          Spacer()
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
      }
      .buttonStyle(.veilRow)
      .accessibilityIdentifier("tailscaleSignOutButton")
    }
  }

  // MARK: - Discovered Peers Section

  private var peersSection: some View {
    let totalCount = max(tailnetService.peers.count, Int(tailnetService.embeddedPeerCount))
    let cachedEntries = tailnetService.cachedHostPeerEntries

    return VStack(alignment: .leading, spacing: 6) {
      Text("Tailnet 设备（\(totalCount)）")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      if !tailnetService.peers.isEmpty {
        VStack(spacing: 0) {
          ForEach(Array(tailnetService.peers.enumerated()), id: \.element.id) { index, peer in
            HStack(spacing: 10) {
              Image(systemName: peerIconName(os: peer.os))
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(peer.isMacHostCandidate ? Color.accentColor : .secondary)
                .frame(width: 24)

              VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                  Text(peer.name)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                  if peer.sameUser {
                    Text("同账号")
                      .font(.system(size: 10.5, weight: .semibold))
                      .foregroundStyle(Color.accentColor)
                      .padding(.horizontal, 6)
                      .padding(.vertical, 2)
                      .background(Color.accentColor.opacity(0.14), in: Capsule())
                  }
                }
                Text(peer.ip)
                  .font(.system(size: 12.5).monospacedDigit())
                  .foregroundStyle(.secondary)
              }

              Spacer()

              if !peer.os.isEmpty {
                Text(peer.os)
                  .font(.system(size: 12))
                  .foregroundStyle(.tertiary)
              }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            if index + 1 < tailnetService.peers.count {
              Divider().padding(.leading, 50)
            }
          }
        }
        .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
      } else if !cachedEntries.isEmpty {
        VStack(spacing: 0) {
          ForEach(Array(cachedEntries.enumerated()), id: \.element.id) { index, entry in
            HStack(spacing: 10) {
              Image(systemName: "desktopcomputer")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 24)

              VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                  Text("主机 \(entry.shortHostKey)…")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.primary)
                  Text("已缓存对端")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                }
                Text(entry.ip)
                  .font(.system(size: 12.5).monospacedDigit())
                  .foregroundStyle(.secondary)
              }

              Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            if index + 1 < cachedEntries.count {
              Divider().padding(.leading, 50)
            }
          }
        }
        .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

        Text("内置内核已上报在线节点总数（\(totalCount) 台）与最近拨号缓存的主机 Peer IP；实时 Endpoint、直连/中继判定与 RTT 对比请在会话内打开「调试信息」查看。")
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
          .padding(.horizontal, 6)
      } else if totalCount > 0 {
        Text("Tailnet 在线共 \(totalCount) 台节点，发起连接后将记录命中的对端 IP、Endpoint 与路径诊断。")
          .font(.system(size: 14))
          .foregroundStyle(.secondary)
          .padding(16)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
      } else {
        Text("暂无其它在线节点。")
          .font(.system(size: 14))
          .foregroundStyle(.secondary)
          .padding(16)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
      }
    }
  }

  private func peerIconName(os: String) -> String {
    switch os.lowercased() {
    case "macos": "desktopcomputer"
    case "ios": "iphone"
    case "android": "smartphone"
    case "linux": "server.rack"
    case "windows": "pc"
    default: "network"
    }
  }
}

private struct IdentifiableURL: Identifiable {
  let id: String
  let url: URL

  init(url: URL) {
    self.id = url.absoluteString
    self.url = url
  }
}

private struct TailscaleSafariView: UIViewControllerRepresentable {
  let url: URL

  func makeUIViewController(context: Context) -> SFSafariViewController {
    let controller = SFSafariViewController(url: url)
    controller.dismissButtonStyle = .close
    return controller
  }

  func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}

// MARK: - Cloudflare Settings Subpage

struct CloudflareSettingsView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.verticalSizeClass) private var verticalSizeClass

  @Bindable var cloudflareService: CloudflareRemoteService

  private var isCompactLandscape: Bool {
    verticalSizeClass == .compact
  }

  @State private var apiTokenDraft: String = ""
  @State private var showPermissions: Bool = false
  @State private var showAPITokenFallback: Bool = false

  var body: some View {
    VStack(spacing: 0) {
      headerBar

      ScrollView(showsIndicators: false) {
        VStack(alignment: .leading, spacing: 20) {
          if cloudflareService.isSignedIn {
            accountAndMailboxSection
            discoveredHostsSection
            usageSection
          } else {
            signInSection
            permissionsSection
          }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 28)
        .frame(maxWidth: isCompactLandscape ? 680 : .infinity)
        .frame(maxWidth: .infinity)
      }
      .veilCrispSheetScrollView()
    }
    .veilSolidGroupedSheetCanvas()
    .toolbar(.hidden, for: .navigationBar)
    .task {
      if cloudflareService.isSignedIn {
        await cloudflareService.refreshAll(forceUsage: false)
      }
    }
  }

  private var headerBar: some View {
    SystemGlassContainer(spacing: 10) {
      ZStack {
        Text("Cloudflare")
          .font(.system(size: 17, weight: .semibold))
          .foregroundStyle(.primary)

        HStack {
          Button {
            dismiss()
          } label: {
            Image(systemName: "chevron.left")
              .font(.system(size: 15, weight: .semibold))
              .foregroundStyle(.primary)
              .frame(width: 36, height: 36)
              .systemGlassCircle(interactive: true)
          }
          .buttonStyle(.veilCompactIcon)
          .accessibilityLabel("返回")

          Spacer()

          if cloudflareService.isSignedIn {
            Button {
              Task {
                await cloudflareService.refreshAll(forceUsage: true)
              }
            } label: {
              Group {
                if cloudflareService.isRefreshing {
                  ProgressView()
                    .controlSize(.small)
                } else {
                  Image(systemName: "arrow.clockwise")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(.primary)
                }
              }
              .frame(width: 36, height: 36)
              .systemGlassCircle(interactive: true)
            }
            .buttonStyle(.veilCompactIcon)
            .disabled(cloudflareService.isRefreshing)
            .accessibilityLabel("刷新")
          }
        }
      }
    }
    .padding(.horizontal, 16)
    .padding(.top, isCompactLandscape ? 10 : 14)
    .padding(.bottom, isCompactLandscape ? 6 : 10)
    .background(VeilSurface.groupedSheetBackground)
  }

  // MARK: - Signed-Out View

  private var signInSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Cloudflare 远程连接")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(alignment: .leading, spacing: 12) {
        Text("通过您自己的 Cloudflare 账号建立 P2P 打洞或 TURN 加密中转通道。请确保 Mac 端也已登录同一个 Cloudflare 账号并开启「远程连接」注册主机。")
          .font(.system(size: 14))
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)

        if let error = cloudflareService.lastError, !error.isEmpty {
          HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
              .font(.system(size: 14))
              .foregroundStyle(VeilSurface.errorRed)
              .padding(.top, 2)
            Text(error)
              .font(.system(size: 13.5))
              .foregroundStyle(VeilSurface.errorRed)
              .fixedSize(horizontal: false, vertical: true)
          }
        }

        if cloudflareService.isOAuthConfigured {
          Button {
            Task {
              await cloudflareService.signInWithOAuth()
            }
          } label: {
            HStack(spacing: 8) {
              if cloudflareService.authenticatingKind == .oauth {
                ProgressView()
                  .controlSize(.small)
                  .tint(.white)
              } else {
                Image(systemName: "person.badge.key.fill")
                  .font(.system(size: 14.5, weight: .semibold))
                  .foregroundStyle(.white)
              }
              Text(cloudflareService.authenticatingKind == .oauth ? "正在授权…" : "使用 Cloudflare 账号登录")
                .font(.system(size: 15.5, weight: .semibold))
                .foregroundStyle(.white)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .background(Color.accentColor, in: Capsule())
          }
          .buttonStyle(.veilControl)
          .disabled(cloudflareService.isAuthenticating)
          .accessibilityIdentifier("cloudflareOAuthLoginButton")

          Text("点击后将打开 Cloudflare 官方授权页，授权完成后自动返回 Veil。")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

          Divider()

          Button {
            withAnimation(VeilMotion.panel) {
              showAPITokenFallback.toggle()
            }
          } label: {
            HStack {
              Text("使用 API 令牌登录（备用）")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Color.accentColor)
              Spacer()
              Image(systemName: showAPITokenFallback ? "chevron.up" : "chevron.down")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
          }
          .buttonStyle(.veilRow)
          .accessibilityIdentifier("cloudflareTokenFallbackToggle")

          if showAPITokenFallback {
            apiTokenEntryContent
              .transition(.opacity)
          }
        } else {
          HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle")
              .font(.system(size: 14))
              .foregroundStyle(Color.accentColor)
              .padding(.top, 2)
            Text("当前构建未内置 OAuth 客户端配置，请使用 Cloudflare API 令牌（Token）直接登录。")
              .font(.system(size: 12.5))
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }

          apiTokenEntryContent
        }
      }
      .padding(16)
      .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

      Text(CloudflareOAuth.freeTierSummary)
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
    }
  }

  @ViewBuilder
  private var apiTokenEntryContent: some View {
    VStack(alignment: .leading, spacing: 10) {
      VStack(alignment: .leading, spacing: 6) {
        Text("API 令牌（Token）")
          .font(.system(size: 13, weight: .medium))
          .foregroundStyle(.primary)

        SecureField("粘贴 Cloudflare API Token", text: $apiTokenDraft)
          .font(.system(size: 14.5))
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .padding(.horizontal, 12)
          .frame(height: 42)
          .background(VeilSurface.groupedSheetSubcardBackground, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
          .accessibilityIdentifier("cloudflareTokenField")

        Text("必需权限：Account Settings:Read、D1:Edit；可选权限：Account Analytics:Read（仅用于读取用量统计，令牌保存于系统钥匙串）")
          .font(.system(size: 11.5))
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }

      let trimmedToken = apiTokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)
      let isTokenLoading = cloudflareService.authenticatingKind == .apiToken
      Button {
        let token = trimmedToken
        apiTokenDraft = ""
        Task {
          await cloudflareService.signInWithAPIToken(token)
        }
      } label: {
        HStack(spacing: 8) {
          if isTokenLoading {
            ProgressView()
              .controlSize(.small)
              .tint(cloudflareService.isOAuthConfigured ? Color.accentColor : Color.white)
          }
          Text(isTokenLoading ? "正在验证…" : "使用 API 令牌登录")
            .font(.system(size: 15.5, weight: .semibold))
        }
        .foregroundStyle(
          trimmedToken.isEmpty && !isTokenLoading
            ? Color(uiColor: .tertiaryLabel)
            : (cloudflareService.isOAuthConfigured ? Color.accentColor : Color.white)
        )
        .frame(maxWidth: .infinity)
        .frame(height: 44)
        .background(
          (trimmedToken.isEmpty || cloudflareService.isOAuthConfigured)
            ? VeilSurface.groupedSheetSubcardBackground
            : Color.accentColor,
          in: Capsule()
        )
      }
      .buttonStyle(.veilControl)
      .disabled(trimmedToken.isEmpty || cloudflareService.isAuthenticating)
      .accessibilityIdentifier("cloudflareTokenLoginButton")
    }
  }

  private struct ClientPermission {
    let symbol: String
    let title: String
    let detail: String
  }

  private var clientPermissions: [ClientPermission] {
    var items = [
      ClientPermission(
        symbol: "person.text.rectangle",
        title: "Account Settings:Read（必需）",
        detail: "识别所属 Cloudflare 账号，定位与 Mac 端同一账号下的远程信箱。"
      ),
      ClientPermission(
        symbol: "cylinder.split.1x2",
        title: "D1:Edit（必需）",
        detail: "读取 Mac 注册的主机地址与 TURN 中继凭据并收发 ICE 信令；Veil 不会创建 D1 数据库或 TURN 密钥。"
      ),
      ClientPermission(
        symbol: "chart.bar",
        title: "Account Analytics:Read（可选）",
        detail: "仅用于在设置页展示 D1 与 TURN 用量统计，未授权不影响远程连接。"
      ),
    ]
    if cloudflareService.isOAuthConfigured {
      items.append(
        ClientPermission(
          symbol: "arrow.clockwise.circle",
          title: "保持登录状态（OAuth）",
          detail: "自动续期访问凭证，避免每小时重新授权。"
        )
      )
    }
    return items
  }

  private var permissionsSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Button {
        withAnimation(VeilMotion.panel) {
          showPermissions.toggle()
        }
      } label: {
        HStack {
          Text("授权用途说明")
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
          Spacer()
          Image(systemName: showPermissions ? "chevron.up" : "chevron.down")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 6)
      }
      .buttonStyle(.veilRow)

      if showPermissions {
        let items = clientPermissions
        VStack(spacing: 0) {
          ForEach(Array(items.enumerated()), id: \.element.title) { index, perm in
            HStack(alignment: .top, spacing: 12) {
              Image(systemName: perm.symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 24)
                .padding(.top, 2)
              VStack(alignment: .leading, spacing: 2) {
                Text(perm.title)
                  .font(.system(size: 14.5, weight: .medium))
                  .foregroundStyle(.primary)
                Text(perm.detail)
                  .font(.system(size: 12.5))
                  .foregroundStyle(.secondary)
                  .fixedSize(horizontal: false, vertical: true)
              }
              Spacer(minLength: 0)
            }
            .padding(14)

            if index + 1 < items.count {
              Divider().padding(.leading, 50)
            }
          }
        }
        .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .transition(.opacity)
      }
    }
  }

  // MARK: - Signed-In View

  private var accountAndMailboxSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("账号与信箱")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(spacing: 0) {
        HStack {
          Text("认证方式")
            .font(.system(size: 16))
            .foregroundStyle(.primary)
          Spacer()
          Text(cloudflareService.authKind == .oauth ? "Cloudflare 账号（OAuth）" : "API 令牌")
            .font(.system(size: 15))
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 48)

        if let account = cloudflareService.account {
          Divider().padding(.leading, 16)
          HStack(spacing: 12) {
            Text("账号名称")
              .font(.system(size: 16))
              .foregroundStyle(.primary)
            Spacer(minLength: 12)
            if cloudflareService.accounts.count > 1 {
              Picker(
                "账号名称",
                selection: Binding(
                  get: { account.id },
                  set: { nextID in
                    if let target = cloudflareService.accounts.first(where: { $0.id == nextID }) {
                      Task {
                        await cloudflareService.selectAccount(target)
                      }
                    }
                  }
                )
              ) {
                ForEach(cloudflareService.accounts, id: \.id) { candidate in
                  Text(candidate.name).tag(candidate.id)
                }
              }
              .pickerStyle(.menu)
              .labelsHidden()
              .menuOrder(.fixed)
              .font(.system(size: 15))
              .tint(.secondary)
              .fixedSize(horizontal: true, vertical: false)
              .disabled(cloudflareService.isRefreshing)
              .accessibilityIdentifier("cloudflareAccountMenu")
            } else {
              Text(account.name)
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            }
          }
          .padding(.horizontal, 16)
          .frame(minHeight: 48)
        }

        Divider().padding(.leading, 16)
        HStack {
          Text("D1 信箱（pinnace）")
            .font(.system(size: 16))
            .foregroundStyle(.primary)
          Spacer()
          HStack(spacing: 6) {
            Circle()
              .fill(cloudflareService.hasMailbox ? VeilSurface.onlineGreen : Color.orange)
              .frame(width: 8, height: 8)
            Text(cloudflareService.hasMailbox ? "已就绪" : "等待 Mac 创建")
              .font(.system(size: 15, weight: .medium))
              .foregroundStyle(cloudflareService.hasMailbox ? VeilSurface.onlineGreen : .secondary)
          }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 48)

        if let error = cloudflareService.lastError, !error.isEmpty {
          Divider().padding(.leading, 16)
          HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
              .font(.system(size: 14))
              .foregroundStyle(VeilSurface.errorRed)
              .padding(.top, 2)
            Text(error)
              .font(.system(size: 13))
              .foregroundStyle(VeilSurface.errorRed)
              .fixedSize(horizontal: false, vertical: true)
          }
          .padding(16)
        }

        Divider().padding(.leading, 16)

        Button(role: .destructive) {
          Task {
            await cloudflareService.signOut()
          }
        } label: {
          HStack {
            Text("退出登录")
              .font(.system(size: 16))
              .foregroundStyle(VeilSurface.errorRed)
            Spacer()
          }
          .padding(.horizontal, 16)
          .frame(minHeight: 48)
          .contentShape(Rectangle())
        }
        .buttonStyle(.veilRow)
        .accessibilityIdentifier("cloudflareSignOutButton")
      }
      .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
  }

  private var discoveredHostsSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("云端发现的 Mac（\(cloudflareService.hosts.count)）")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      if cloudflareService.hosts.isEmpty {
        Text(
          cloudflareService.hasMailbox
            ? "当前还没有注册到该账号的 Mac，请确认 Mac 端已登录同一个 Cloudflare 账号并开启「远程连接」。"
            : "请先在 Mac 端登录同一个 Cloudflare 账号并开启「远程连接」，Mac 会自动创建「pinnace」D1 信箱并登记地址。"
        )
        .font(.system(size: 13.5))
        .foregroundStyle(.secondary)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
      } else {
        VStack(spacing: 0) {
          ForEach(Array(cloudflareService.hosts.enumerated()), id: \.element.key) { index, host in
            HStack(spacing: 12) {
              Image(systemName: "desktopcomputer")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 24)

              VStack(alignment: .leading, spacing: 2) {
                Text(host.name)
                  .font(.system(size: 15, weight: .medium))
                  .foregroundStyle(.primary)
                Text(host.addresses.isEmpty ? "通过 ICE/TURN 远程信令" : host.addresses.joined(separator: " · "))
                  .font(.system(size: 12).monospacedDigit())
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
              }

              Spacer()

              Text(String(host.key.prefix(8)))
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            if index + 1 < cloudflareService.hosts.count {
              Divider().padding(.leading, 52)
            }
          }
        }
        .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
      }
    }
  }

  private var usageSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("免费额度与用量")
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)

      VStack(spacing: 0) {
        Toggle(isOn: $cloudflareService.paysForWorkers) {
          Text("已订阅 Workers Paid 套餐")
            .font(.system(size: 16))
            .foregroundStyle(.primary)
        }
        .tint(Color.accentColor)
        .padding(.horizontal, 16)
        .frame(minHeight: 48)

        if let usage = cloudflareService.usage {
          let meters = usage.meters(paysForWorkers: cloudflareService.paysForWorkers)
          ForEach(meters, id: \.title) { meter in
            Divider().padding(.leading, 16)
            VStack(alignment: .leading, spacing: 6) {
              HStack {
                Text(meter.title)
                  .font(.system(size: 15, weight: .medium))
                  .foregroundStyle(.primary)
                Spacer()
                Text(meter.detailTooltip)
                  .font(.system(size: 12.5).monospacedDigit())
                  .foregroundStyle(.secondary)
              }
              ProgressView(value: meter.fraction)
                .tint(meter.fraction > 0.85 ? VeilSurface.errorRed : Color.accentColor)
              Text(meter.summaryText)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
          }
        } else if let usageError = cloudflareService.usageError {
          Divider().padding(.leading, 16)
          Text(usageError)
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      .background(VeilSurface.groupedSheetCardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
  }
}
