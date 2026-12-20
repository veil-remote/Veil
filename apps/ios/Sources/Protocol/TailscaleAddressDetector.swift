import Darwin
import Foundation

/// Detects active Tailscale addresses (`100.64.0.0/10`, `fd7a:115c:a1e0::/48`, `.ts.net`) and system VPN / Surge Fake-IP tunnels.
public enum TailscaleAddressDetector {
  /// Classification of active system VPN / tunnel interfaces observed via `getifaddrs`.
  public enum SystemTunnelMode: String, Sendable, Equatable, Hashable {
    case nativeTailscale
    case proxyVPNTunnel
    case genericVPNTunnel
    case none

    public var displayName: String {
      switch self {
      case .nativeTailscale: "系统 Tailscale VPN"
      case .proxyVPNTunnel: "代理 VPN（Surge 等 Fake-IP TUN）"
      case .genericVPNTunnel: "系统 VPN 隧道"
      case .none: "未检测到系统 VPN 接口"
      }
    }
  }

  /// Snapshot of local Tailscale and `utun*` VPN interfaces.
  public struct SystemTunnelSummary: Sendable, Equatable, Hashable {
    public let tailnetIPv4: String?
    public let tailnetIPv6: String?
    public let proxyTunnelInterface: String?
    public let proxyTunnelIPv4: String?
    public let activeUTunInterfaces: [String]

    public static let empty = SystemTunnelSummary(
      tailnetIPv4: nil,
      tailnetIPv6: nil,
      proxyTunnelInterface: nil,
      proxyTunnelIPv4: nil,
      activeUTunInterfaces: []
    )

    public init(
      tailnetIPv4: String?,
      tailnetIPv6: String?,
      proxyTunnelInterface: String?,
      proxyTunnelIPv4: String?,
      activeUTunInterfaces: [String]
    ) {
      self.tailnetIPv4 = tailnetIPv4
      self.tailnetIPv6 = tailnetIPv6
      self.proxyTunnelInterface = proxyTunnelInterface
      self.proxyTunnelIPv4 = proxyTunnelIPv4
      self.activeUTunInterfaces = activeUTunInterfaces
    }

    public var hasNativeTailscale: Bool {
      tailnetIPv4 != nil || tailnetIPv6 != nil
    }

    public var hasProxyVPNTunnel: Bool {
      proxyTunnelIPv4 != nil
    }

    public var mode: SystemTunnelMode {
      if hasNativeTailscale {
        return .nativeTailscale
      }
      if hasProxyVPNTunnel {
        return .proxyVPNTunnel
      }
      if !activeUTunInterfaces.isEmpty {
        return .genericVPNTunnel
      }
      return .none
    }
  }

  /// Returns `true` when `address` is a valid IPv4 address inside `100.64.0.0/10`.
  public static func isTailnetIPv4(_ address: String) -> Bool {
    guard let octets = parseIPv4Octets(address) else { return false }
    return octets[0] == 100 && (octets[1] & 0xC0) == 64
  }

  /// Returns `true` when `address` is inside the RFC 2544 benchmark range `198.18.0.0/15` used by Surge / Clash Fake-IP TUN.
  public static func isFakeIPTunnelIPv4(_ address: String) -> Bool {
    guard let octets = parseIPv4Octets(address) else { return false }
    return octets[0] == 198 && (octets[1] & 0xFE) == 18
  }

  /// Returns `true` when `address` is a valid IPv6 address inside Tailscale's `fd7a:115c:a1e0::/48` ULA prefix.
  public static func isTailnetIPv6(_ address: String) -> Bool {
    let normalized = normalizeAddressForIPv6(address)
    guard !normalized.isEmpty else { return false }
    var addr6 = in6_addr()
    guard normalized.withCString({ inet_pton(AF_INET6, $0, &addr6) }) == 1 else {
      return false
    }
    return withUnsafeBytes(of: addr6) { bytes in
      bytes.count >= 6
        && bytes[0] == 0xFD
        && bytes[1] == 0x7A
        && bytes[2] == 0x11
        && bytes[3] == 0x5C
        && bytes[4] == 0xA1
        && bytes[5] == 0xE0
    }
  }

  /// Returns `true` when `address` is a Tailscale MagicDNS hostname (`*.ts.net`).
  public static func isTailnetMagicDNS(_ address: String) -> Bool {
    var cleaned = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    while cleaned.hasSuffix(".") {
      cleaned.removeLast()
    }
    return cleaned.hasSuffix(".ts.net") && cleaned.count > ".ts.net".count
  }

  /// Returns `true` when `address` (with optional port, brackets, zone ID, or `::ffff:` prefix) belongs to Tailscale.
  public static func isTailnetAddress(_ address: String) -> Bool {
    let norm = normalizeHost(address)
    guard !norm.isEmpty else { return false }
    return isTailnetIPv4(norm) || isTailnetIPv6(norm) || isTailnetMagicDNS(norm)
  }

  /// Scans active network interfaces in a single pass for native Tailscale, Surge Fake-IP TUN (`198.18.0.0/15`), and `utun*` VPN interfaces.
  public static func currentSystemTunnelSummary() -> SystemTunnelSummary {
    var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifaddrPointer) == 0, let firstAddr = ifaddrPointer else {
      return .empty
    }
    defer { freeifaddrs(ifaddrPointer) }

    var utunV4Match: String?
    var fallbackV4Match: String?
    var utunV6Match: String?
    var fallbackV6Match: String?
    var proxyInterface: String?
    var proxyIPv4: String?
    var activeUTuns: [String] = []
    var seenUTuns = Set<String>()

    var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
    while let ptr = cursor {
      let interface = ptr.pointee
      cursor = interface.ifa_next

      let flags = Int32(interface.ifa_flags)
      let isUpAndRunning = (flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING)
      let isLoopback = (flags & IFF_LOOPBACK) != 0
      guard isUpAndRunning, !isLoopback, let addr = interface.ifa_addr else { continue }

      let ifName = String(cString: interface.ifa_name)
      let isUTun = ifName.hasPrefix("utun")
      let family = addr.pointee.sa_family

      if family == UInt8(AF_INET) {
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        let sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
        var sinAddr = sin.sin_addr
        guard inet_ntop(AF_INET, &sinAddr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
          continue
        }
        let ip = decodeCString(buffer)
        if isUTun, seenUTuns.insert(ifName).inserted {
          activeUTuns.append(ifName)
        }
        if isTailnetIPv4(ip) {
          if isUTun {
            if utunV4Match == nil { utunV4Match = ip }
          } else if fallbackV4Match == nil {
            fallbackV4Match = ip
          }
        } else if isUTun, isFakeIPTunnelIPv4(ip), proxyIPv4 == nil {
          proxyInterface = ifName
          proxyIPv4 = ip
        }
      } else if family == UInt8(AF_INET6) {
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        let sin6 = addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
        var sin6Addr = sin6.sin6_addr
        guard inet_ntop(AF_INET6, &sin6Addr, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil else {
          continue
        }
        let ip = decodeCString(buffer)
        if isUTun, !isLinkLocalIPv6(sin6Addr), seenUTuns.insert(ifName).inserted {
          activeUTuns.append(ifName)
        }
        guard isTailnetIPv6(ip) else { continue }
        if isUTun {
          if utunV6Match == nil { utunV6Match = ip }
        } else if fallbackV6Match == nil {
          fallbackV6Match = ip
        }
      }
    }

    return SystemTunnelSummary(
      tailnetIPv4: utunV4Match ?? fallbackV4Match,
      tailnetIPv6: utunV6Match ?? fallbackV6Match,
      proxyTunnelInterface: proxyInterface,
      proxyTunnelIPv4: proxyIPv4,
      activeUTunInterfaces: activeUTuns
    )
  }

  /// Scans active network interfaces (`utun*` prioritized) for a Tailscale IPv4 address.
  public static func currentTailnetIPv4() -> String? {
    currentSystemTunnelSummary().tailnetIPv4
  }

  /// Scans active network interfaces (`utun*` prioritized) for a Tailscale IPv6 (`fd7a:115c:a1e0::/48`) address.
  public static func currentTailnetIPv6() -> String? {
    currentSystemTunnelSummary().tailnetIPv6
  }

  private static func parseIPv4Octets(_ address: String) -> [UInt8]? {
    let parts = address.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 4 else { return nil }
    var octets: [UInt8] = []
    octets.reserveCapacity(4)
    for part in parts {
      guard !part.isEmpty, let byte = UInt8(part) else { return nil }
      octets.append(byte)
    }
    return octets
  }

  private static func isLinkLocalIPv6(_ addr6: in6_addr) -> Bool {
    withUnsafeBytes(of: addr6) { bytes in
      bytes.count >= 2 && bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80
    }
  }

  private static func decodeCString(_ buffer: [CChar]) -> String {
    let nulIndex = buffer.firstIndex(of: 0) ?? buffer.count
    return String(decoding: buffer[..<nulIndex].map { UInt8(bitPattern: $0) }, as: UTF8.self)
  }

  private static func normalizeAddressForIPv6(_ address: String) -> String {
    var trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.hasPrefix("["), let closing = trimmed.firstIndex(of: "]") {
      trimmed = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closing])
    }
    if let percent = trimmed.firstIndex(of: "%") {
      trimmed = String(trimmed[..<percent])
    }
    return trimmed
  }

  private static func normalizeHost(_ raw: String) -> String {
    var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }

    if trimmed.hasPrefix("[") {
      if let closing = trimmed.firstIndex(of: "]") {
        trimmed = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closing])
      }
    } else if trimmed.count(where: { $0 == ":" }) == 1,
              let colon = trimmed.lastIndex(of: ":")
    {
      trimmed = String(trimmed[..<colon])
    }

    if let percent = trimmed.firstIndex(of: "%") {
      trimmed = String(trimmed[..<percent])
    }

    if trimmed.lowercased().hasPrefix("::ffff:") {
      let mapped = String(trimmed.dropFirst("::ffff:".count))
      if !mapped.isEmpty {
        trimmed = mapped
      }
    }
    return trimmed
  }
}
