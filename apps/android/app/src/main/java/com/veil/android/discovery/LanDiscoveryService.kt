package com.veil.android.discovery

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.util.Log
import androidx.compose.runtime.Immutable
import com.veil.protocol.Relay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executor

@Immutable
data class DiscoveredHost(
    val hostKey: String,
    val displayName: String,
    val hostName: String?,
    val address: String,
    val port: Int,
    val serviceName: String,
)

/**
 * Discovers Pinnace/Veil hosts advertising `_pinnace._tcp.` on the local network via [NsdManager],
 * extracting TXT `key` and `host` hints (`Protocol/v1.md` §10).
 */
class LanDiscoveryService(context: Context) {
    private val nsdManager = context.getSystemService(Context.NSD_SERVICE) as NsdManager
    private val discoveredMap = ConcurrentHashMap<String, DiscoveredHost>()
    private val infoCallbacks = ConcurrentHashMap<String, NsdManager.ServiceInfoCallback>()

    private val _discoveredHosts = MutableStateFlow<List<DiscoveredHost>>(emptyList())
    val discoveredHosts: StateFlow<List<DiscoveredHost>> = _discoveredHosts.asStateFlow()

    private val _isScanning = MutableStateFlow(false)
    val isScanning: StateFlow<Boolean> = _isScanning.asStateFlow()

    private var discoveryListener: NsdManager.DiscoveryListener? = null
    private val directExecutor = Executor { it.run() }

    @Synchronized
    fun startDiscovery() {
        if (_isScanning.value) return
        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(serviceType: String) {
                _isScanning.value = true
            }

            override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                if (!serviceInfo.serviceType.contains(Relay.BONJOUR_TYPE)) return
                resolve(serviceInfo)
            }

            override fun onServiceLost(serviceInfo: NsdServiceInfo) {
                unregisterCallback(serviceInfo.serviceName)
                discoveredMap.remove(serviceInfo.serviceName)
                publish()
            }

            override fun onDiscoveryStopped(serviceType: String) {
                _isScanning.value = false
            }

            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                Log.w(TAG, "onStartDiscoveryFailed code=$errorCode")
                _isScanning.value = false
            }

            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {
                Log.w(TAG, "onStopDiscoveryFailed code=$errorCode")
                _isScanning.value = false
            }
        }
        discoveryListener = listener
        runCatching {
            nsdManager.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, listener)
        }.onFailure {
            Log.w(TAG, "discoverServices failed: ${it.message}")
            discoveryListener = null
            _isScanning.value = false
        }
    }

    @Synchronized
    fun stopDiscovery() {
        discoveryListener?.let { listener ->
            runCatching { nsdManager.stopServiceDiscovery(listener) }
        }
        discoveryListener = null
        infoCallbacks.values.forEach { cb ->
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                runCatching { nsdManager.unregisterServiceInfoCallback(cb) }
            }
        }
        infoCallbacks.clear()
        _isScanning.value = false
    }

    private fun resolve(serviceInfo: NsdServiceInfo) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val callback = object : NsdManager.ServiceInfoCallback {
                override fun onServiceInfoCallbackRegistrationFailed(errorCode: Int) {
                    Log.w(TAG, "registerServiceInfoCallback failed code=$errorCode")
                }

                override fun onServiceUpdated(updated: NsdServiceInfo) {
                    recordResolved(updated)
                }

                override fun onServiceLost() {
                    discoveredMap.remove(serviceInfo.serviceName)
                    publish()
                }

                override fun onServiceInfoCallbackUnregistered() = Unit
            }
            unregisterCallback(serviceInfo.serviceName)
            infoCallbacks[serviceInfo.serviceName] = callback
            runCatching {
                nsdManager.registerServiceInfoCallback(serviceInfo, directExecutor, callback)
            }.onFailure {
                infoCallbacks.remove(serviceInfo.serviceName)
            }
        } else {
            @Suppress("DEPRECATION")
            runCatching {
                nsdManager.resolveService(
                    serviceInfo,
                    object : NsdManager.ResolveListener {
                        override fun onResolveFailed(info: NsdServiceInfo, errorCode: Int) {
                            Log.d(TAG, "resolveService failed name=${info.serviceName} code=$errorCode")
                        }

                        override fun onServiceResolved(info: NsdServiceInfo) {
                            recordResolved(info)
                        }
                    },
                )
            }
        }
    }

    private fun unregisterCallback(serviceName: String) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            infoCallbacks.remove(serviceName)?.let { cb ->
                runCatching { nsdManager.unregisterServiceInfoCallback(cb) }
            }
        }
    }

    private fun recordResolved(info: NsdServiceInfo) {
        val addr = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            info.hostAddresses.firstOrNull()?.hostAddress
        } else {
            @Suppress("DEPRECATION")
            info.host?.hostAddress
        } ?: return
        val port = info.port.takeIf { it in 1..65535 } ?: Relay.DEFAULT_PORT
        val attrs = info.attributes
        val key = attrs[Relay.TXT_KEY]?.toString(Charsets.UTF_8)?.trim()?.lowercase().orEmpty()
        val hostName = attrs[Relay.TXT_HOST]?.toString(Charsets.UTF_8)?.trim()?.takeIf { it.isNotEmpty() }
        val discovered = DiscoveredHost(
            hostKey = key,
            displayName = info.serviceName,
            hostName = hostName,
            address = addr,
            port = port,
            serviceName = info.serviceName,
        )
        discoveredMap[info.serviceName] = discovered
        publish()
    }

    private fun publish() {
        _discoveredHosts.value = discoveredMap.values.sortedBy { it.displayName.lowercase() }
    }

    companion object {
        private const val TAG = "LanDiscovery"
        private const val SERVICE_TYPE = "${Relay.BONJOUR_TYPE}."
    }
}
