import PinnaceProtocol
import SwiftUI
import UIKit

/// Cached per-host transport telemetry captured during background wall probes.
public struct HostWallProbeMeta: Equatable, Sendable {
  public let endpoint: HostEndpoint
  public let carrier: TransportCarrier
  public let rttMs: UInt32
  public let updatedAt: Date

  public init(
    endpoint: HostEndpoint,
    carrier: TransportCarrier,
    rttMs: UInt32,
    updatedAt: Date = .now
  ) {
    self.endpoint = endpoint
    self.carrier = carrier
    self.rttMs = rttMs
    self.updatedAt = updatedAt
  }
}

/// View model representing a single Mac tile on `MultiHostWallView`.
public struct HostWallTileItem: Identifiable {
  public var id: String { host.id }
  public let host: TrustedHost
  public let previewImage: UIImage?
  public let isOnline: Bool
  public let isLocked: Bool
  public let isOffline: Bool
  public let isConnecting: Bool
  public let isActiveSession: Bool
  public let statusText: String
  public let errorText: String?
  public let routeBadgeText: String?
  public let addressSubtitle: String
  public let lastUpdatedAt: Date?

  public init(
    host: TrustedHost,
    previewImage: UIImage?,
    isOnline: Bool,
    isLocked: Bool,
    isOffline: Bool,
    isConnecting: Bool,
    isActiveSession: Bool,
    statusText: String,
    errorText: String?,
    routeBadgeText: String?,
    addressSubtitle: String,
    lastUpdatedAt: Date?
  ) {
    self.host = host
    self.previewImage = previewImage
    self.isOnline = isOnline
    self.isLocked = isLocked
    self.isOffline = isOffline
    self.isConnecting = isConnecting
    self.isActiveSession = isActiveSession
    self.statusText = statusText
    self.errorText = errorText
    self.routeBadgeText = routeBadgeText
    self.addressSubtitle = addressSubtitle
    self.lastUpdatedAt = lastUpdatedAt
  }
}

/// Pure layout & polling cadence constants for `MultiHostWallView`.
public enum MultiHostWallLayout {
  public static let pollIntervalMilliseconds: Int = 6500

  static let timeFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "zh_CN")
    formatter.timeZone = .current
    formatter.dateFormat = "HH:mm:ss"
    return formatter
  }()

  public static func columnCount(
    hostCount: Int,
    isRegularWidth: Bool,
    isLandscape: Bool
  ) -> Int {
    guard isRegularWidth || isLandscape else {
      return 2
    }
    return hostCount <= 2 ? 2 : 3
  }
}

/// High-density Apple-style multi-Mac live/near-live overview wall.
/// Shares `HostListView`'s existing connection flow, hero geometry namespaces, and black-screen preview filter.
public struct MultiHostWallView<MoreMenu: View>: View {
  public let items: [HostWallTileItem]
  public let isRegularWidth: Bool
  public let isLandscape: Bool
  public let isPollingActive: Bool
  public let isRefreshing: Bool
  public let lastRefreshedAt: Date?
  public let liftedHeroHostKey: String?
  public let heroNamespace: Namespace.ID
  public let sheetTransitionNamespace: Namespace.ID
  public let onSelectHost: (TrustedHost) -> Void
  public let onManualRefresh: () async -> Void
  public let onPollTick: () async -> Void
  public let onCardRectChanged: (String, CGRect) -> Void
  public let onThumbRectChanged: (String, CGRect) -> Void
  @ViewBuilder public let moreMenuContent: (TrustedHost) -> MoreMenu

  public init(
    items: [HostWallTileItem],
    isRegularWidth: Bool,
    isLandscape: Bool,
    isPollingActive: Bool,
    isRefreshing: Bool,
    lastRefreshedAt: Date?,
    liftedHeroHostKey: String?,
    heroNamespace: Namespace.ID,
    sheetTransitionNamespace: Namespace.ID,
    onSelectHost: @escaping (TrustedHost) -> Void,
    onManualRefresh: @escaping () async -> Void,
    onPollTick: @escaping () async -> Void,
    onCardRectChanged: @escaping (String, CGRect) -> Void,
    onThumbRectChanged: @escaping (String, CGRect) -> Void,
    @ViewBuilder moreMenuContent: @escaping (TrustedHost) -> MoreMenu
  ) {
    self.items = items
    self.isRegularWidth = isRegularWidth
    self.isLandscape = isLandscape
    self.isPollingActive = isPollingActive
    self.isRefreshing = isRefreshing
    self.lastRefreshedAt = lastRefreshedAt
    self.liftedHeroHostKey = liftedHeroHostKey
    self.heroNamespace = heroNamespace
    self.sheetTransitionNamespace = sheetTransitionNamespace
    self.onSelectHost = onSelectHost
    self.onManualRefresh = onManualRefresh
    self.onPollTick = onPollTick
    self.onCardRectChanged = onCardRectChanged
    self.onThumbRectChanged = onThumbRectChanged
    self.moreMenuContent = moreMenuContent
  }

  private var onlineCount: Int {
    items.count(where: { $0.isOnline || $0.isActiveSession })
  }

  private var gridSpacing: CGFloat {
    isRegularWidth ? 14 : 10
  }

  private var resolvedColumns: [GridItem] {
    let count = MultiHostWallLayout.columnCount(
      hostCount: items.count,
      isRegularWidth: isRegularWidth,
      isLandscape: isLandscape
    )
    return Array(repeating: GridItem(.flexible(), spacing: gridSpacing), count: count)
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      statusStrip

      LazyVGrid(columns: resolvedColumns, spacing: gridSpacing) {
        ForEach(items) { item in
          wallTileCard(item)
            .id(item.id)
        }
      }
      .animation(VeilMotion.emphasis, value: items.map(\.id))
    }
    .accessibilityIdentifier("multiHostWallView")
    .task(id: isPollingActive) {
      guard isPollingActive else { return }
      if lastRefreshedAt == nil || Date().timeIntervalSince(lastRefreshedAt!) >= 3.0 {
        await onPollTick()
      }
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(MultiHostWallLayout.pollIntervalMilliseconds))
        guard !Task.isCancelled else { break }
        await onPollTick()
      }
    }
  }

  private var statusStrip: some View {
    HStack(spacing: 8) {
      Circle()
        .fill(isPollingActive ? VeilSurface.onlineGreen : Color(uiColor: .tertiaryLabel))
        .frame(width: 7, height: 7)

      Text("总览墙 · 在线 \(onlineCount)/\(items.count)")
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(.primary)
        .lineLimit(1)

      Text(statusFreshnessLabel)
        .font(.system(size: 11.5).monospacedDigit())
        .foregroundStyle(.secondary)
        .lineLimit(1)

      Spacer(minLength: 4)

      Button {
        HapticFeedback.shared.impact(.light)
        Task {
          await onManualRefresh()
        }
      } label: {
        Group {
          if isRefreshing {
            ProgressView()
              .controlSize(.mini)
          } else {
            Image(systemName: "arrow.clockwise")
              .font(.system(size: 13, weight: .semibold))
              .foregroundStyle(.secondary)
          }
        }
        .frame(width: 30, height: 30)
        .contentShape(Circle())
      }
      .buttonStyle(.veilCompactIcon)
      .disabled(isRefreshing)
      .accessibilityLabel("刷新总览墙")
      .accessibilityIdentifier("multiHostWallRefreshButton")
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 7)
    .background(VeilSurface.cardBackground, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
  }

  private var statusFreshnessLabel: String {
    if isRefreshing {
      return "刷新中…"
    }
    if let lastRefreshedAt {
      return "实时轮询中 · \(MultiHostWallLayout.timeFormatter.string(from: lastRefreshedAt))"
    }
    return "准备就绪"
  }

  private func wallTileCard(_ item: HostWallTileItem) -> some View {
    let host = item.host
    let isLifted = liftedHeroHostKey == host.hostKey
    let cardCornerRadius: CGFloat = 14

    return ZStack(alignment: .bottomTrailing) {
      Button {
        HapticFeedback.shared.impact(.light)
        onSelectHost(host)
      } label: {
        VStack(alignment: .leading, spacing: 7) {
          let thumbBox = Color.clear
            .aspectRatio(16.0 / 10.0, contentMode: .fit)
            .overlay {
              if !isLifted {
                thumbnailSurface(for: item)
                  .opacity(item.isOffline ? 0.68 : 1.0)
              }
            }
            .overlay(alignment: .topLeading) {
              if !isLifted {
                statusBadge(for: item)
                  .padding(6)
              }
            }
            .overlay(alignment: .topTrailing) {
              if !isLifted, let routeBadge = item.routeBadgeText, !routeBadge.isEmpty {
                routeBadgePill(routeBadge)
                  .padding(6)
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
                onThumbRectChanged(host.hostKey, rect)
              }
            }

          if isLifted {
            thumbBox
              .opacity(0.28)
          } else {
            thumbBox
              .matchedGeometryEffect(id: "heroThumb_\(host.hostKey)", in: heroNamespace)
          }

          VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
              let titleView = Text(host.displayName)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(item.isOffline ? Color.secondary : Color.primary)
                .lineLimit(1)
                .opacity(isLifted ? 0 : 1)

              if isLifted {
                titleView
              } else {
                titleView
                  .matchedGeometryEffect(
                    id: "heroTitle_\(host.hostKey)",
                    in: heroNamespace,
                    properties: .position
                  )
              }

              if host.isPinned {
                Image(systemName: "pin.fill")
                  .font(.system(size: 9.5, weight: .semibold))
                  .foregroundStyle(Color.accentColor.opacity(0.85))
                  .opacity(isLifted ? 0.28 : 1.0)
              }
            }
            .padding(.trailing, 24)

            if let errorText = item.errorText, !errorText.isEmpty {
              Text(errorText)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(VeilSurface.errorRed)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.trailing, 24)
            } else {
              Text(item.addressSubtitle)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.trailing, 24)
            }
          }
          .padding(.horizontal, 2)
          .opacity(isLifted ? 0.28 : 1.0)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.veilCard)
      .accessibilityIdentifier("wallHostCard_\(host.shortKey)")

      Menu {
        moreMenuContent(host)
      } label: {
        Image(systemName: "ellipsis")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(.secondary)
          .frame(width: 24, height: 22)
          .contentShape(Rectangle())
      }
      .buttonStyle(.veilCompactIcon)
      .opacity(isLifted ? 0.28 : 1.0)
      .accessibilityIdentifier("wallHostMoreMenu_\(host.shortKey)")
    }
    .padding(7.5)
    .background {
      let cardShape = RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
      if isLifted {
        cardShape.fill(VeilSurface.cardBackground.opacity(0.28))
      } else {
        cardShape
          .fill(VeilSurface.cardBackground)
          .matchedGeometryEffect(id: "heroCardSurface_\(host.hostKey)", in: heroNamespace)
      }
    }
    .shadow(color: .black.opacity(isLifted ? 0.01 : 0.04), radius: 5, y: 2)
    .onGeometryChange(for: CGRect.self) { proxy in
      proxy.frame(in: .named("hostRootStageSpace"))
    } action: { rect in
      if rect.width > 10, rect.height > 10 {
        onCardRectChanged(host.hostKey, rect)
      }
    }
    .contextMenu {
      moreMenuContent(host)
    }
    .matchedTransitionSource(id: host.id, in: sheetTransitionNamespace) { source in
      source
        .background(.clear)
        .clipShape(RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous))
    }
  }

  @ViewBuilder
  private func thumbnailSurface(for item: HostWallTileItem) -> some View {
    if let preview = item.previewImage {
      Image(uiImage: preview)
        .resizable()
        .scaledToFill()
    } else {
      ZStack {
        LinearGradient(
          colors: [
            Color(red: 36 / 255, green: 40 / 255, blue: 50 / 255),
            Color(red: 20 / 255, green: 22 / 255, blue: 30 / 255),
          ],
          startPoint: .topLeading,
          endPoint: .bottomTrailing
        )

        Image(systemName: "desktopcomputer")
          .font(.system(size: 22, weight: .medium))
          .foregroundStyle(Color.white.opacity(0.58))
      }
    }
  }

  private func statusBadge(for item: HostWallTileItem) -> some View {
    let badgeFill = Color(red: 18 / 255, green: 20 / 255, blue: 24 / 255).opacity(0.84)
    let lockAmber = Color(red: 1.0, green: 0.72, blue: 0.24)

    return HStack(spacing: 4) {
      if item.isConnecting {
        ProgressView()
          .controlSize(.mini)
          .tint(.white)
          .scaleEffect(0.68)
          .frame(width: 10, height: 10)
      } else if item.isLocked {
        Image(systemName: "lock.fill")
          .font(.system(size: 8, weight: .bold))
          .foregroundStyle(lockAmber)
      } else {
        Circle()
          .fill(item.isOnline || item.isActiveSession ? VeilSurface.onlineGreen : Color.white.opacity(0.40))
          .frame(width: 6, height: 6)
      }

      Text(compactStatusLabel(for: item))
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(Color.white.opacity(0.92))
        .lineLimit(1)
    }
    .padding(.horizontal, 6.5)
    .padding(.vertical, 3)
    .background(badgeFill, in: Capsule())
  }

  private func routeBadgePill(_ text: String) -> some View {
    Text(text)
      .font(.system(size: 9.5, weight: .medium).monospacedDigit())
      .foregroundStyle(Color.white.opacity(0.88))
      .lineLimit(1)
      .padding(.horizontal, 6)
      .padding(.vertical, 3)
      .background(
        Color(red: 18 / 255, green: 20 / 255, blue: 24 / 255).opacity(0.78),
        in: Capsule()
      )
  }

  private func compactStatusLabel(for item: HostWallTileItem) -> String {
    if item.isConnecting { return "连接中" }
    if item.isActiveSession { return "已连接" }
    if item.isLocked { return "已锁屏" }
    if item.isOnline { return "在线" }
    if item.isOffline { return "离线" }
    return "未确认"
  }
}
