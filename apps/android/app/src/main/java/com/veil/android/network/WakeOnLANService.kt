package com.veil.android.network

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.NetworkInterface

data class WakeResult(
    val sentTargets: Int,
    val normalizedMac: String?,
    val targets: List<String> = emptyList(),
    val errorMessage: String? = null,
) {
    val isSuccess: Boolean get() = errorMessage == null && sentTargets > 0
}

/**
 * IEEE 802.3 Wake-on-LAN magic packet service (`6x 0xFF` + `16x MAC`, 102 bytes).
 * Broadcasts 3 bursts over UDP ports `9` and `7` to explicit broadcast, active interface
 * directed broadcasts, inferred `/24` LAN broadcasts from host endpoints, and `255.255.255.255`.
 */
object WakeOnLANService {
    private const val MAGIC_BYTES = 102
    private const val BURST_COUNT = 3
    private const val BURST_INTERVAL_MS = 120L
    private val WOL_PORTS = intArrayOf(9, 7)

    fun normalizeMacAddress(raw: String): String? {
        val hex = raw.trim().replace(Regex("[:\\-.\\s]"), "").uppercase()
        if (hex.length != 12) return null
        if (!hex.all { it in '0'..'9' || it in 'A'..'F' }) return null
        return hex.chunked(2).joinToString(":")
    }

    fun parseMacBytes(raw: String): ByteArray? {
        val normalized = normalizeMacAddress(raw) ?: return null
        val parts = normalized.split(":")
        return ByteArray(6) { idx -> parts[idx].toInt(16).toByte() }
    }

    fun buildMagicPacket(macBytes: ByteArray): ByteArray {
        require(macBytes.size == 6) { "MAC address must be 6 bytes" }
        val packet = ByteArray(MAGIC_BYTES)
        for (i in 0 until 6) packet[i] = 0xFF.toByte()
        for (rep in 0 until 16) {
            System.arraycopy(macBytes, 0, packet, 6 + rep * 6, 6)
        }
        return packet
    }

    fun isValidIPv4(raw: String): Boolean {
        val trimmed = raw.trim()
        val octets = trimmed.split(".")
        if (octets.size != 4) return false
        return octets.all { part ->
            if (part.isEmpty() || part.length > 3 || !part.all(Char::isDigit)) return@all false
            val v = part.toIntOrNull() ?: return@all false
            v in 0..255
        }
    }

    fun inferDirectedBroadcastFromEndpoint(rawAddress: String): String? {
        val trimmed = rawAddress.trim()
        if (trimmed.isEmpty() || trimmed.startsWith("[")) return null
        val hostPart = trimmed.substringBefore(':').trim()
        if (!isValidIPv4(hostPart)) return null
        val octets = hostPart.split(".")
        return "${octets[0]}.${octets[1]}.${octets[2]}.255"
    }

    suspend fun sendWakePacket(
        macAddress: String,
        hostAddresses: List<String>,
        explicitBroadcast: String? = null,
    ): WakeResult = withContext(Dispatchers.IO) {
        val normalized = normalizeMacAddress(macAddress)
            ?: return@withContext WakeResult(
                sentTargets = 0,
                normalizedMac = null,
                errorMessage = "MAC 地址格式无效（示例：AA:BB:CC:DD:EE:FF）",
            )
        val macBytes = parseMacBytes(normalized)
            ?: return@withContext WakeResult(
                sentTargets = 0,
                normalizedMac = normalized,
                errorMessage = "MAC 地址解析失败",
            )
        val payload = buildMagicPacket(macBytes)

        val targets = LinkedHashSet<String>()
        explicitBroadcast?.trim()?.takeIf { it.isNotEmpty() }?.let { explicit ->
            if (!isValidIPv4(explicit)) {
                return@withContext WakeResult(
                    sentTargets = 0,
                    normalizedMac = normalized,
                    errorMessage = "广播地址格式无效（示例：192.168.1.255）",
                )
            }
            targets.add(explicit)
        }
        runCatching {
            val interfaces = NetworkInterface.getNetworkInterfaces()
            while (interfaces != null && interfaces.hasMoreElements()) {
                val iface = interfaces.nextElement()
                if (!iface.isUp || iface.isLoopback) continue
                iface.interfaceAddresses.forEach { ifaceAddr ->
                    val bcast = ifaceAddr.broadcast
                    if (bcast is Inet4Address) {
                        bcast.hostAddress?.let(targets::add)
                    }
                }
            }
        }
        hostAddresses.forEach { endpoint ->
            inferDirectedBroadcastFromEndpoint(endpoint)?.let(targets::add)
        }
        targets.add("255.255.255.255")

        val resolvedTargets = targets.mapNotNull { ip ->
            runCatching { InetAddress.getByName(ip) }.getOrNull()?.let { ip to it }
        }
        if (resolvedTargets.isEmpty()) {
            return@withContext WakeResult(
                sentTargets = 0,
                normalizedMac = normalized,
                errorMessage = "没有可用的局域网广播地址",
            )
        }

        var sentPackets = 0
        var lastError: String? = null
        runCatching {
            DatagramSocket().use { socket ->
                socket.broadcast = true
                for (burst in 0 until BURST_COUNT) {
                    for ((_, addr) in resolvedTargets) {
                        for (port in WOL_PORTS) {
                            runCatching {
                                socket.send(DatagramPacket(payload, payload.size, addr, port))
                                sentPackets++
                            }.onFailure { lastError = it.message }
                        }
                    }
                    if (burst + 1 < BURST_COUNT) delay(BURST_INTERVAL_MS)
                }
            }
        }.onFailure { lastError = it.message }

        if (sentPackets > 0) {
            WakeResult(
                sentTargets = resolvedTargets.size,
                normalizedMac = normalized,
                targets = resolvedTargets.map { it.first },
                errorMessage = null,
            )
        } else {
            WakeResult(
                sentTargets = 0,
                normalizedMac = normalized,
                targets = resolvedTargets.map { it.first },
                errorMessage = lastError ?: "发送唤醒魔术包失败",
            )
        }
    }
}
