import SwiftUI

/// Renders Tailscale peer, endpoint, DERP region, handshake latency, path comparison, and race attempt diagnostics
/// inside `SessionDiagnosticsSheet`.
public struct TailscaleDiagnosticsSectionView: View {
  public let session: PinnaceSessionClient

  public init(session: PinnaceSessionClient) {
    self.session = session
  }

  public var body: some View {
    let diag = session.tailscaleDiagnosticsSnapshot

    Group {
      Section("Tailscale 与路径诊断") {
        HStack(spacing: 8) {
          Text("通道判定")
          Spacer()
          Text(diag.channelKindTitle)
            .foregroundStyle(.secondary)
          Text(diag.deliveryModeTitle)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(diag.isRelayed ? Color.orange : VeilSurface.onlineGreen)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
              (diag.isRelayed ? Color.orange : VeilSurface.onlineGreen).opacity(0.16),
              in: Capsule()
            )
        }

        VStack(alignment: .leading, spacing: 3) {
          HStack {
            Text("对端节点")
            Spacer()
            if let peerIP = diag.peerIP {
              Text("\(diag.peerName ?? "Mac") · \(peerIP)")
                .font(.system(size: 14).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            } else {
              Text(diag.peerName ?? "—")
                .foregroundStyle(.secondary)
            }
          }
          if let role = diag.peerRoleLabel {
            Text(role)
              .font(.system(size: 11.5))
              .foregroundStyle(.tertiary)
          }
        }

        if let cachedIP = diag.cachedEmbeddedPeerIP, cachedIP != diag.peerIP {
          LabeledContent("内置缓存对端") {
            Text(cachedIP)
              .font(.system(size: 14).monospacedDigit())
              .foregroundStyle(.secondary)
          }
        }

        LabeledContent("当前 Endpoint") {
          Text(diag.endpointDisplay)
            .font(.system(size: 14).monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
        }

        LabeledContent("DERP 区域") {
          Text(diag.derpRegionLabel)
            .font(.system(size: 14).monospacedDigit())
            .foregroundStyle(diag.isCustomDerpWarningActive && diag.isRelayed ? Color.orange : .secondary)
            .lineLimit(1)
            .truncationMode(.tail)
        }

        if diag.isCustomDerpWarningActive {
          HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
              .font(.system(size: 13))
              .foregroundStyle(Color.orange)
              .padding(.top, 2)
            Text("内置节点首选自建 DERP (#\(diag.derpRegionID ?? 900))。若中继使用自签证书且未配置 CertName，内置节点无法通过其收发打洞信令而退化为 DERP 中继；建议优先保持 Surge / 系统 Tailscale 直连。")
              .font(.system(size: 12))
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
          .padding(.vertical, 2)
        }

        LabeledContent("握手耗时") {
          Text(diag.handshakeDurationMs.map { "\($0) ms" } ?? "—")
            .font(.system(size: 14).monospacedDigit())
            .foregroundStyle(.secondary)
        }

        LabeledContent("实时 RTT") {
          if diag.rttMs > 0 {
            Text("\(diag.rttMs) ms")
              .font(.system(size: 14).monospacedDigit())
              .foregroundStyle(.secondary)
          } else {
            Text(diag.carrier == .stream ? "— (TCP)" : "—")
              .font(.system(size: 14).monospacedDigit())
              .foregroundStyle(.secondary)
          }
        }

        VStack(alignment: .leading, spacing: 3) {
          HStack {
            Text("接收吞吐")
            Spacer()
            Text(diag.liveThroughputMbps > 0 ? String(format: "%.2f Mbps", diag.liveThroughputMbps) : "—")
              .font(.system(size: 14).monospacedDigit())
              .foregroundStyle(.secondary)
          }
          if diag.peakThroughputMbps > 0 || diag.avgThroughputMbps > 0 {
            Text(
              String(
                format: "均值 %.2f Mbps · 峰值 %.2f Mbps",
                diag.avgThroughputMbps,
                diag.peakThroughputMbps
              )
            )
            .font(.system(size: 11.5).monospacedDigit())
            .foregroundStyle(.tertiary)
          }
        }
      }

      Section("系统 / Surge vs 应用内路径对比") {
        pathComparisonRow(
          title: "系统 / Surge 直连",
          subtitle: systemTunnelStatusDescription(diag.systemTunnelSummary),
          isActive: diag.routeSource == .systemTailscale,
          activeBadgeText: "当前直连",
          isRelayed: false,
          diag: diag,
          raceSummary: summarizeOrigin(
            in: diag.raceReport,
            matching: { $0.origin == .systemTailscale }
          )
        )

        pathComparisonRow(
          title: "应用内 Tailscale",
          subtitle: embeddedStatusDescription(diag),
          isActive: diag.routeSource == .embeddedTailnetDirect || diag.routeSource == .embeddedTailnetRelay,
          activeBadgeText: diag.routeSource == .embeddedTailnetRelay ? "当前 DERP 中继" : "当前直连",
          isRelayed: diag.routeSource == .embeddedTailnetRelay,
          diag: diag,
          raceSummary: summarizeOrigin(
            in: diag.raceReport,
            matching: { $0.origin == .embeddedTailnet }
          )
        )
      }

      if let report = diag.raceReport, !report.attempts.isEmpty {
        Section {
          ForEach(report.attempts) { attempt in
            raceAttemptRow(attempt)
          }
        } header: {
          Text("最近连接竞速（共 \(report.attempts.count) 路）")
        } footer: {
          Text("总耗时 \(report.totalElapsedMs) ms · \(report.systemTunnelMode.displayName)")
            .font(.system(size: 12).monospacedDigit())
        }
      }
    }
  }

  @ViewBuilder
  private func pathComparisonRow(
    title: String,
    subtitle: String,
    isActive: Bool,
    activeBadgeText: String,
    isRelayed: Bool,
    diag: TailscaleSessionDiagnostics,
    raceSummary: String
  ) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 8) {
        Text(title)
          .font(.system(size: 15, weight: .medium))
        Spacer()
        if isActive {
          let badgeColor = isRelayed ? Color.orange : VeilSurface.onlineGreen
          Text(activeBadgeText)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(badgeColor)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(badgeColor.opacity(0.16), in: Capsule())
        } else {
          Text("备用")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
        }
      }

      Text(subtitle)
        .font(.system(size: 12.5).monospacedDigit())
        .foregroundStyle(.secondary)

      HStack(spacing: 10) {
        Text(raceSummary)
          .font(.system(size: 11.5).monospacedDigit())
          .foregroundStyle(.tertiary)
        if isActive {
          Spacer()
          let rttText = diag.rttMs > 0 ? "\(diag.rttMs) ms" : "—"
          let mbpsText = diag.liveThroughputMbps > 0 ? String(format: "%.2f Mbps", diag.liveThroughputMbps) : "—"
          Text("RTT \(rttText) · \(mbpsText)")
            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
            .foregroundStyle(isRelayed ? Color.orange : VeilSurface.onlineGreen)
        }
      }
    }
    .padding(.vertical, 2)
  }

  @ViewBuilder
  private func raceAttemptRow(_ attempt: ConnectionRaceAttemptRecord) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(attempt.stage)
          .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
          .foregroundStyle(.secondary)
          .padding(.horizontal, 6)
          .padding(.vertical, 2)
          .background(Color.white.opacity(0.08), in: Capsule())

        Text(originDisplayName(attempt.origin))
          .font(.system(size: 13.5, weight: .medium))

        Text(attempt.endpoint)
          .font(.system(size: 13).monospacedDigit())
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)

        Spacer()

        outcomeLabel(attempt)
      }

      HStack(spacing: 8) {
        if attempt.headStartDelayMs > 0 {
          Text("让跑 \(attempt.headStartDelayMs) ms")
            .font(.system(size: 11).monospacedDigit())
            .foregroundStyle(.tertiary)
        }
        if case .failed(let reason) = attempt.outcome, !reason.isEmpty {
          Text(reason)
            .font(.system(size: 11.5))
            .foregroundStyle(VeilSurface.errorRed.opacity(0.9))
            .lineLimit(2)
        }
      }
    }
    .padding(.vertical, 2)
  }

  @ViewBuilder
  private func outcomeLabel(_ attempt: ConnectionRaceAttemptRecord) -> some View {
    switch attempt.outcome {
    case .won(let carrier, let pathKind, _):
      let isRelayed = pathKind.isRelay
      let color = isRelayed ? Color.orange : VeilSurface.onlineGreen
      Text("胜出 · \(carrier.displayName) · \(attempt.elapsedMs) ms")
        .font(.system(size: 12, weight: .semibold).monospacedDigit())
        .foregroundStyle(color)
    case .failed:
      Text("失败 · \(attempt.elapsedMs) ms")
        .font(.system(size: 12, weight: .medium).monospacedDigit())
        .foregroundStyle(VeilSurface.errorRed)
    case .cancelled:
      Text(attempt.elapsedMs > 0 ? "已取消 · \(attempt.elapsedMs) ms" : "已取消")
        .font(.system(size: 12).monospacedDigit())
        .foregroundStyle(.secondary)
    }
  }

  private func systemTunnelStatusDescription(_ summary: TailscaleAddressDetector.SystemTunnelSummary) -> String {
    if let v4 = summary.tailnetIPv4 {
      return "原生接口 \(v4) · 直连内核/WireGuard"
    }
    if let proxyIP = summary.proxyTunnelIPv4 {
      let iface = summary.proxyTunnelInterface ?? "utun"
      return "检测到 \(iface) (\(proxyIP)) · Surge 接管 100.x"
    }
    if !summary.activeUTunInterfaces.isEmpty {
      return "活跃隧道 \(summary.activeUTunInterfaces.joined(separator: ", ")) · 直接竞速 100.x"
    }
    return "未检测到本地 VPN 接口 · 仍参与系统 100.x 竞速"
  }

  private func embeddedStatusDescription(_ diag: TailscaleSessionDiagnostics) -> String {
    guard diag.embeddedConnected else {
      return "未启用 · 仅在需要兜底时开启"
    }
    let name = diag.embeddedHostname ?? "内置节点"
    let ip = diag.embeddedIPv4 ?? "无 IP"
    return "\(name) (\(ip)) · \(diag.embeddedPeerCount) 节点 · 首选 \(diag.embeddedPreferredDerpDisplay)"
  }

  private func summarizeOrigin(
    in report: ConnectionRaceReport?,
    matching predicate: (ConnectionRaceAttemptRecord) -> Bool
  ) -> String {
    guard let report else { return "暂无竞速记录" }
    let items = report.attempts.filter(predicate)
    guard !items.isEmpty else { return "本次未参与竞速" }
    if let won = items.first(where: {
      if case .won = $0.outcome { return true }
      return false
    }) {
      return "本次胜出 · 耗时 \(won.elapsedMs) ms"
    }
    if let failed = items.first(where: {
      if case .failed = $0.outcome { return true }
      return false
    }) {
      return "本次失败 · 耗时 \(failed.elapsedMs) ms"
    }
    return "已在胜出后取消"
  }

  private func originDisplayName(_ origin: ConnectionDialOrigin) -> String {
    switch origin {
    case .direct: "直连"
    case .systemTailscale: "系统/Surge"
    case .embeddedTailnet: "应用内节点"
    case .cloudflare: "Cloudflare"
    }
  }
}
