import Darwin
import Foundation

public enum WakeOnLANError: Error, LocalizedError, Equatable, Sendable {
  case invalidMACAddress
  case invalidBroadcastAddress(String)
  case socketCreationFailed(Int32)
  case broadcastOptionFailed(Int32)
  case allSendsFailed(Int32)

  public var errorDescription: String? {
    switch self {
    case .invalidMACAddress:
      return "MAC 地址格式无效，请输入 6 字节十六进制地址（如 AA:BB:CC:DD:EE:FF）。"
    case .invalidBroadcastAddress(let address):
      return "广播地址「\(address)」格式无效，请输入有效的 IPv4 地址（如 192.168.1.255）。"
    case .socketCreationFailed(let code):
      return "无法创建唤醒网络套接字（错误码 \(code)）。"
    case .broadcastOptionFailed(let code):
      return "无法开启局域网广播权限（错误码 \(code)）。"
    case .allSendsFailed(let code):
      return "唤醒魔术包发送失败，请检查本地网络权限与 Wi-Fi 连接（错误码 \(code)）。"
    }
  }
}

public struct WakeOnLANResult: Equatable, Sendable {
  public let normalizedMAC: String
  public let targetAddresses: [String]
  public let ports: [UInt16]
  public let burstCount: Int
  public let framesSent: Int
  public let failedSends: Int
  public let sentAt: Date

  public init(
    normalizedMAC: String,
    targetAddresses: [String],
    ports: [UInt16],
    burstCount: Int,
    framesSent: Int,
    failedSends: Int,
    sentAt: Date = .now
  ) {
    self.normalizedMAC = normalizedMAC
    self.targetAddresses = targetAddresses
    self.ports = ports
    self.burstCount = burstCount
    self.framesSent = framesSent
    self.failedSends = failedSends
    self.sentAt = sentAt
  }

  public var summaryText: String {
    let targets = targetAddresses.joined(separator: "、")
    if targets.isEmpty {
      return "已发送 \(framesSent) 帧唤醒魔术包"
    }
    return "已向 \(targets) 发送 \(framesSent) 帧唤醒魔术包"
  }
}

/// Standard IEEE 802.3 UDP Magic Packet sender (`6 × 0xFF` + `16 × MAC`).
public enum WakeOnLANService {
  public static let defaultPorts: [UInt16] = [9, 7]
  public static let defaultBurstCount: Int = 3

  /// Parses a MAC address formatted with `:`, `-`, `.` or raw 12 hex characters.
  /// Rejects all-zero (`00:00:00:00:00:00`) and broadcast (`FF:FF:FF:FF:FF:FF`) addresses.
  public static func parseMACBytes(_ raw: String) -> [UInt8]? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }

    var hexChars: [Character] = []
    hexChars.reserveCapacity(12)
    for ch in trimmed {
      if ch == ":" || ch == "-" || ch == "." || ch.isWhitespace {
        continue
      }
      guard ch.isHexDigit else { return nil }
      hexChars.append(ch)
    }

    guard hexChars.count == 12 else { return nil }
    var bytes: [UInt8] = []
    bytes.reserveCapacity(6)
    for idx in stride(from: 0, to: 12, by: 2) {
      let pair = String([hexChars[idx], hexChars[idx + 1]])
      guard let byte = UInt8(pair, radix: 16) else { return nil }
      bytes.append(byte)
    }

    guard bytes.count == 6 else { return nil }
    let isAllZero = bytes.allSatisfy { $0 == 0x00 }
    let isAllFF = bytes.allSatisfy { $0 == 0xFF }
    guard !isAllZero && !isAllFF else { return nil }
    return bytes
  }

  /// Normalizes a valid MAC string to uppercase colon-separated `AA:BB:CC:DD:EE:FF`.
  public static func normalizeMACAddress(_ raw: String) -> String? {
    guard let bytes = parseMACBytes(raw) else { return nil }
    return bytes.map { String(format: "%02X", $0) }.joined(separator: ":")
  }

  /// Returns `true` when `raw` is a valid dotted-quad IPv4 address.
  public static func isValidIPv4(_ raw: String) -> Bool {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    var addr = in_addr()
    return trimmed.withCString { inet_pton(AF_INET, $0, &addr) } == 1
  }

  /// Builds a 102-byte Magic Packet (`6 × 0xFF` + `16 × 6-byte MAC`).
  public static func buildMagicPacket(macBytes: [UInt8]) -> Data {
    precondition(macBytes.count == 6, "MAC address must be exactly 6 bytes")
    var data = Data(repeating: 0xFF, count: 6)
    data.reserveCapacity(102)
    for _ in 0..<16 {
      data.append(contentsOf: macBytes)
    }
    return data
  }

  /// Resolves deduplicated IPv4 broadcast targets in priority order:
  /// 1. Explicit `customBroadcastSubnet` (if valid IPv4)
  /// 2. Active local non-utun IPv4 interface directed broadcasts
  /// 3. `/24` directed broadcasts inferred from private IPv4 `hostEndpoints`
  /// 4. Limited broadcast `255.255.255.255`
  public static func resolveBroadcastAddresses(
    hostEndpoints: [HostEndpoint],
    customBroadcastSubnet: String? = nil
  ) -> [String] {
    var ordered: [String] = []
    var seen = Set<String>()

    func appendUnique(_ address: String) {
      let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
      guard isValidIPv4(trimmed), seen.insert(trimmed).inserted else { return }
      ordered.append(trimmed)
    }

    if let custom = customBroadcastSubnet?.trimmingCharacters(in: .whitespacesAndNewlines),
       !custom.isEmpty
    {
      appendUnique(custom)
    }

    for interfaceBroadcast in activeInterfaceDirectedBroadcasts() {
      appendUnique(interfaceBroadcast)
    }

    for endpoint in hostEndpoints {
      if let inferred = inferredPrivateSlash24Broadcast(from: endpoint.host) {
        appendUnique(inferred)
      }
    }

    appendUnique("255.255.255.255")
    return ordered
  }

  /// Sends a multi-burst IEEE 802.3 Magic Packet over UDP broadcast to ports `9` and `7`.
  public static func sendWakePacket(
    macAddress: String,
    hostEndpoints: [HostEndpoint] = [],
    customBroadcastSubnet: String? = nil,
    ports: [UInt16] = defaultPorts,
    burstCount: Int = defaultBurstCount,
    interBurstDelay: Duration = .milliseconds(60)
  ) async throws -> WakeOnLANResult {
    guard let macBytes = parseMACBytes(macAddress),
          let normalizedMAC = normalizeMACAddress(macAddress)
    else {
      throw WakeOnLANError.invalidMACAddress
    }

    let trimmedSubnet = customBroadcastSubnet?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if !trimmedSubnet.isEmpty && !isValidIPv4(trimmedSubnet) {
      throw WakeOnLANError.invalidBroadcastAddress(trimmedSubnet)
    }

    let effectivePorts = ports.isEmpty ? defaultPorts : ports
    let effectiveBursts = max(1, burstCount)
    let targets = resolveBroadcastAddresses(
      hostEndpoints: hostEndpoints,
      customBroadcastSubnet: trimmedSubnet.isEmpty ? nil : trimmedSubnet
    )
    let packetBytes = [UInt8](buildMagicPacket(macBytes: macBytes))

    let outcome = try await Task.detached(priority: .userInitiated) {
      let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
      if fd < 0 {
        throw WakeOnLANError.socketCreationFailed(errno)
      }
      defer { Darwin.close(fd) }

      var broadcastEnable: Int32 = 1
      let bcastStatus = Darwin.setsockopt(
        fd,
        SOL_SOCKET,
        SO_BROADCAST,
        &broadcastEnable,
        socklen_t(MemoryLayout<Int32>.size)
      )
      if bcastStatus != 0 {
        throw WakeOnLANError.broadcastOptionFailed(errno)
      }

      var noSigPipe: Int32 = 1
      _ = Darwin.setsockopt(
        fd,
        SOL_SOCKET,
        SO_NOSIGPIPE,
        &noSigPipe,
        socklen_t(MemoryLayout<Int32>.size)
      )

      var framesSent = 0
      var failedSends = 0
      var lastErrno: Int32 = 0

      for burstIndex in 0..<effectiveBursts {
        if burstIndex > 0 {
          try? await Task.sleep(for: interBurstDelay)
        }
        for targetIP in targets {
          var inAddr = in_addr()
          guard targetIP.withCString({ inet_pton(AF_INET, $0, &inAddr) }) == 1 else {
            failedSends += effectivePorts.count
            continue
          }
          for port in effectivePorts {
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            addr.sin_addr = inAddr

            let sent = packetBytes.withUnsafeBytes { rawBuffer -> Int in
              guard let base = rawBuffer.baseAddress else { return -1 }
              return withUnsafePointer(to: &addr) { addrPtr in
                addrPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                  Darwin.sendto(
                    fd,
                    base,
                    rawBuffer.count,
                    0,
                    saPtr,
                    socklen_t(MemoryLayout<sockaddr_in>.size)
                  )
                }
              }
            }
            if sent == packetBytes.count {
              framesSent += 1
            } else {
              failedSends += 1
              lastErrno = errno
            }
          }
        }
      }

      if framesSent == 0 {
        throw WakeOnLANError.allSendsFailed(lastErrno)
      }
      return (framesSent: framesSent, failedSends: failedSends)
    }.value

    return WakeOnLANResult(
      normalizedMAC: normalizedMAC,
      targetAddresses: targets,
      ports: effectivePorts,
      burstCount: effectiveBursts,
      framesSent: outcome.framesSent,
      failedSends: outcome.failedSends,
      sentAt: .now
    )
  }

  // MARK: - Private Network Helpers

  private static func activeInterfaceDirectedBroadcasts() -> [String] {
    var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifaddrPointer) == 0, let firstAddr = ifaddrPointer else {
      return []
    }
    defer { freeifaddrs(ifaddrPointer) }

    var results: [String] = []
    var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr

    while let ptr = cursor {
      let interface = ptr.pointee
      cursor = interface.ifa_next

      let flags = Int32(interface.ifa_flags)
      let required = IFF_UP | IFF_RUNNING | IFF_BROADCAST
      let isEligible = (flags & required) == required && (flags & IFF_LOOPBACK) == 0
      guard isEligible,
            let addr = interface.ifa_addr,
            let netmask = interface.ifa_netmask,
            addr.pointee.sa_family == UInt8(AF_INET),
            netmask.pointee.sa_family == UInt8(AF_INET)
      else { continue }

      let ifName = String(cString: interface.ifa_name)
      if ifName.hasPrefix("utun") {
        continue
      }

      let ipSin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
      let maskSin = netmask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
      let ipHostOrder = UInt32(bigEndian: ipSin.sin_addr.s_addr)
      let maskHostOrder = UInt32(bigEndian: maskSin.sin_addr.s_addr)

      // Skip invalid or host-only masks, link-local (169.254.0.0/16), and Tailscale CGNAT (100.64.0.0/10).
      guard maskHostOrder != 0, maskHostOrder != 0xFFFF_FFFF else { continue }
      let firstOctet = (ipHostOrder >> 24) & 0xFF
      let secondOctet = (ipHostOrder >> 16) & 0xFF
      if firstOctet == 169 && secondOctet == 254 { continue }
      if firstOctet == 100 && (secondOctet & 0xC0) == 64 { continue }

      let broadcastHostOrder = (ipHostOrder & maskHostOrder) | ~maskHostOrder
      var broadcastNetOrder = in_addr(s_addr: broadcastHostOrder.bigEndian)
      var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
      if inet_ntop(AF_INET, &broadcastNetOrder, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil {
        let nulIndex = buffer.firstIndex(of: 0) ?? buffer.count
        let text = String(decoding: buffer[..<nulIndex].map { UInt8(bitPattern: $0) }, as: UTF8.self)
        if !text.isEmpty && text != "255.255.255.255" {
          results.append(text)
        }
      }
    }

    return results
  }

  private static func inferredPrivateSlash24Broadcast(from rawHost: String) -> String? {
    let normalized = ConnectionAddressClassifier.normalizeHost(rawHost)
    guard isValidIPv4(normalized) else { return nil }
    let parts = normalized.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 4,
          let o1 = UInt8(parts[0]),
          let o2 = UInt8(parts[1]),
          let o3 = UInt8(parts[2])
    else { return nil }

    let isPrivateRFC1918 = (o1 == 10)
      || (o1 == 172 && (16...31).contains(o2))
      || (o1 == 192 && o2 == 168)
    guard isPrivateRFC1918 else { return nil }
    return "\(o1).\(o2).\(o3).255"
  }
}
