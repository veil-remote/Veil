package com.veil.android.network

import androidx.compose.runtime.Immutable
import java.net.Inet4Address
import java.net.Inet6Address
import java.net.NetworkInterface

@Immutable
sealed interface SystemTailscaleStatus {
    data object Unavailable : SystemTailscaleStatus

    data class DirectVpn(
        val ipv4: String?,
        val ipv6: String?,
        val interfaceName: String,
    ) : SystemTailscaleStatus {
        val primaryIp: String? get() = ipv4 ?: ipv6
    }

    data class ProxyTun(
        val ipv4: String,
        val interfaceName: String,
    ) : SystemTailscaleStatus
}

/**
 * Detects system-level Tailscale VPN interfaces (`tun*` / `utun*` / `tailscale*`) and Fake-IP
 * proxy TUN ranges (`198.18.0.0/15`), plus route classification helpers for UI captions.
 */
object TailscaleAddressDetector {
    fun scanSystemInterfaces(): SystemTailscaleStatus {
        var proxyTun: SystemTailscaleStatus.ProxyTun? = null
        runCatching {
            val interfaces = NetworkInterface.getNetworkInterfaces() ?: return SystemTailscaleStatus.Unavailable
            while (interfaces.hasMoreElements()) {
                val iface = interfaces.nextElement()
                if (!iface.isUp || iface.isLoopback) continue
                val name = iface.name.orEmpty().lowercase()
                val isTunnel = name.startsWith("tun") || name.startsWith("utun") || name.startsWith("tailscale")
                var foundV4: String? = null
                var foundV6: String? = null
                var foundFakeIp: String? = null
                val addrs = iface.inetAddresses
                while (addrs.hasMoreElements()) {
                    val addr = addrs.nextElement()
                    val raw = addr.address ?: continue
                    if (addr is Inet4Address) {
                        if (isTailscaleCGNAT(raw)) {
                            foundV4 = addr.hostAddress
                        } else if (isTunnel && isFakeIpRange(raw)) {
                            foundFakeIp = addr.hostAddress
                        }
                    } else if (addr is Inet6Address && isTailscaleULA(raw)) {
                        foundV6 = addr.hostAddress?.substringBefore('%')
                    }
                }
                if (foundV4 != null || foundV6 != null) {
                    return SystemTailscaleStatus.DirectVpn(
                        ipv4 = foundV4,
                        ipv6 = foundV6,
                        interfaceName = iface.name,
                    )
                }
                if (foundFakeIp != null && proxyTun == null) {
                    proxyTun = SystemTailscaleStatus.ProxyTun(
                        ipv4 = foundFakeIp,
                        interfaceName = iface.name,
                    )
                }
            }
        }
        return proxyTun ?: SystemTailscaleStatus.Unavailable
    }

    /** RFC 6598 CGNAT `100.64.0.0/10` used by Tailscale IPv4 node addresses. */
    fun isTailscaleCGNAT(ipv4Bytes: ByteArray): Boolean {
        if (ipv4Bytes.size != 4) return false
        val b0 = ipv4Bytes[0].toInt() and 0xFF
        val b1 = ipv4Bytes[1].toInt() and 0xFF
        return b0 == 100 && (b1 and 0xC0) == 64
    }

    /** Tailscale IPv6 ULA prefix `fd7a:115c:a1e0::/48`. */
    fun isTailscaleULA(ipv6Bytes: ByteArray): Boolean {
        if (ipv6Bytes.size != 16) return false
        return (ipv6Bytes[0].toInt() and 0xFF) == 0xFD &&
            (ipv6Bytes[1].toInt() and 0xFF) == 0x7A &&
            (ipv6Bytes[2].toInt() and 0xFF) == 0x11 &&
            (ipv6Bytes[3].toInt() and 0xFF) == 0x5C &&
            (ipv6Bytes[4].toInt() and 0xFF) == 0xA1 &&
            (ipv6Bytes[5].toInt() and 0xFF) == 0xE0
    }

    /** RFC 2544 benchmark range `198.18.0.0/15` commonly used by Fake-IP proxy TUN stacks. */
    fun isFakeIpRange(ipv4Bytes: ByteArray): Boolean {
        if (ipv4Bytes.size != 4) return false
        val b0 = ipv4Bytes[0].toInt() and 0xFF
        val b1 = ipv4Bytes[1].toInt() and 0xFF
        return b0 == 198 && (b1 == 18 || b1 == 19)
    }

    fun isTailscaleIpString(raw: String): Boolean {
        val host = extractHost(raw)
        val ipv4 = parseIPv4Bytes(host)
        if (ipv4 != null) return isTailscaleCGNAT(ipv4)
        return host.lowercase().startsWith("fd7a:115c:a1e0:")
    }

    fun isTailscaleHostString(raw: String): Boolean {
        val host = extractHost(raw).lowercase()
        if (host.endsWith(".ts.net")) return true
        return isTailscaleIpString(raw)
    }

    fun isLanHostString(raw: String): Boolean {
        val host = extractHost(raw).lowercase()
        if (host.endsWith(".local")) return true
        val ipv4 = parseIPv4Bytes(host) ?: return false
        return isPrivateLanIPv4(ipv4)
    }

    fun classifyRouteLabel(rawAddress: String): String {
        val host = extractHost(rawAddress)
        if (host.isEmpty()) return "正在选择最佳通道"
        val lower = host.lowercase()
        val ipv4 = parseIPv4Bytes(host)
        return when {
            ipv4 != null && isTailscaleCGNAT(ipv4) -> "Tailscale · $host"
            lower.startsWith("fd7a:115c:a1e0:") -> "Tailscale · $host"
            lower.endsWith(".ts.net") -> "Tailscale · $host"
            ipv4 != null && isPrivateLanIPv4(ipv4) -> "局域网 · $host"
            lower.endsWith(".local") -> "局域网 · $host"
            else -> host
        }
    }

    private fun extractHost(raw: String): String {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return ""
        if (trimmed.startsWith("[")) {
            val end = trimmed.indexOf(']')
            if (end > 1) return trimmed.substring(1, end)
        }
        val colon = trimmed.lastIndexOf(':')
        return if (colon > 0 && trimmed.indexOf(':') == colon) {
            trimmed.substring(0, colon).trim()
        } else trimmed
    }

    private fun parseIPv4Bytes(host: String): ByteArray? {
        val parts = host.split(".")
        if (parts.size != 4) return null
        val out = ByteArray(4)
        for (i in 0 until 4) {
            val v = parts[i].toIntOrNull() ?: return null
            if (v !in 0..255) return null
            out[i] = v.toByte()
        }
        return out
    }

    private fun isPrivateLanIPv4(b: ByteArray): Boolean {
        val b0 = b[0].toInt() and 0xFF
        val b1 = b[1].toInt() and 0xFF
        return b0 == 10 ||
            (b0 == 172 && b1 in 16..31) ||
            (b0 == 192 && b1 == 168) ||
            (b0 == 127)
    }
}
