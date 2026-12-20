package com.veil.android.network

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.util.Log
import androidx.compose.runtime.Immutable
import com.veil.android.session.FfiConnectionWrapper
import com.veil.android.session.TransportConnection
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import uniffi.pinnace_ffi.Identity
import uniffi.pinnace_ffi.Tailnet
import uniffi.pinnace_ffi.TailnetLogin
import uniffi.pinnace_ffi.TailnetStatus
import uniffi.pinnace_ffi.tailnetGenerateMachineKey
import uniffi.pinnace_ffi.tailnetLoginWithAuthKey
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

@Immutable
sealed interface EmbeddedTailnetState {
    data object SignedOut : EmbeddedTailnetState
    data class SigningIn(val authUrl: String?) : EmbeddedTailnetState
    data object Connecting : EmbeddedTailnetState
    data class Connected(
        val account: String,
        val ipv4: String,
        val hostname: String,
        val preferredDerp: Int,
        val peerCount: Int,
        val error: String = "",
    ) : EmbeddedTailnetState

    data class Error(val message: String) : EmbeddedTailnetState
}

@Immutable
data class TailnetUiState(
    val systemStatus: SystemTailscaleStatus = SystemTailscaleStatus.Unavailable,
    val embeddedState: EmbeddedTailnetState = EmbeddedTailnetState.SignedOut,
    val hostname: String = defaultHostname(),
) {
    val channelSummary: String
        get() = when {
            embeddedState is EmbeddedTailnetState.Connected -> "已连接（内置节点）"
            systemStatus is SystemTailscaleStatus.DirectVpn -> "已连接（系统 VPN）"
            systemStatus is SystemTailscaleStatus.ProxyTun -> "已检测（代理 TUN）"
            embeddedState is EmbeddedTailnetState.Connecting -> "内置节点连接中…"
            embeddedState is EmbeddedTailnetState.SigningIn -> "等待授权…"
            else -> "未连接"
        }

    val activeRouteDescription: String
        get() = when {
            embeddedState is EmbeddedTailnetState.Connected -> {
                val ip = embeddedState.ipv4.ifBlank { "正在分配 IP" }
                "应用内内置节点已在线（$ip），无需占用系统 VPN。"
            }
            systemStatus is SystemTailscaleStatus.DirectVpn -> {
                val ip = systemStatus.primaryIp ?: systemStatus.interfaceName
                "检测到系统 Tailscale VPN 接口（${systemStatus.interfaceName} · $ip）。"
            }
            systemStatus is SystemTailscaleStatus.ProxyTun -> {
                "检测到 Fake-IP 代理 TUN 接口（${systemStatus.interfaceName} · ${systemStatus.ipv4}）；建议直接登录内置节点以获稳定直连。"
            }
            embeddedState is EmbeddedTailnetState.Connecting -> "正在恢复应用内内置 Tailscale 节点…"
            embeddedState is EmbeddedTailnetState.SigningIn -> "请在浏览器中完成授权以启用内置节点。"
            else -> "未检测到系统 Tailscale VPN，可在下方登录内置节点。"
        }

    companion object {
        fun defaultHostname(): String {
            val raw = (Build.MODEL ?: "android").lowercase().replace(Regex("[^a-z0-9-]+"), "-").trim('-')
            val suffix = if (raw.isEmpty()) "android" else raw.take(20)
            return "veil-$suffix"
        }
    }
}

/**
 * Manages system Tailscale interface inspection and the embedded Rust userspace Tailnet node
 * shipped inside `libpinnace_ffi.so` (zero system VPN slot occupied).
 */
class TailnetService(
    private val context: Context,
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO),
) {
    private val stateFile = File(context.filesDir, STATE_FILE_NAME)
    private val _state = MutableStateFlow(TailnetUiState())
    val state: StateFlow<TailnetUiState> = _state.asStateFlow()

    @Volatile private var activeNode: Tailnet? = null
    @Volatile private var pendingLogin: TailnetLogin? = null
    private var watchJob: Job? = null
    private var loginJob: Job? = null

    fun refreshSystemInterfaces() {
        scope.launch {
            val sys = TailscaleAddressDetector.scanSystemInterfaces()
            _state.update { it.copy(systemStatus = sys) }
        }
    }

    fun resumeIfPersisted() {
        scope.launch {
            refreshSystemInterfaces()
            val savedJson = runCatching { readEncryptedState() }.getOrNull() ?: return@launch
            if (savedJson.isBlank() || activeNode != null) return@launch
            _state.update { it.copy(embeddedState = EmbeddedTailnetState.Connecting) }
            try {
                val node = Tailnet.resume(savedJson)
                attachNode(node)
            } catch (t: Throwable) {
                Log.w(TAG, "Tailnet.resume failed: ${t.message}")
                _state.update {
                    it.copy(embeddedState = EmbeddedTailnetState.Error(t.message ?: "恢复内置节点失败"))
                }
            }
        }
    }

    fun startBrowserLogin(controlUrl: String?, onAuthUrlReady: (String) -> Unit) {
        cancelBrowserLogin()
        val normalizedControlUrl = controlUrl?.trim()?.takeIf { it.isNotEmpty() }
        val hostname = _state.value.hostname
        _state.update { it.copy(embeddedState = EmbeddedTailnetState.SigningIn(authUrl = null)) }
        loginJob = scope.launch {
            try {
                val machineKey = tailnetGenerateMachineKey()
                val login = TailnetLogin.start(normalizedControlUrl, hostname, machineKey)
                pendingLogin = login
                val url = login.authUrl()
                _state.update { it.copy(embeddedState = EmbeddedTailnetState.SigningIn(authUrl = url)) }
                withContext(Dispatchers.Main) { onAuthUrlReady(url) }
                val stateJson = login.waitAuthorized()
                pendingLogin = null
                runCatching { login.destroy() }
                persistEncryptedState(stateJson)
                _state.update { it.copy(embeddedState = EmbeddedTailnetState.Connecting) }
                val node = Tailnet.resume(stateJson)
                attachNode(node)
            } catch (t: Throwable) {
                pendingLogin = null
                Log.w(TAG, "Browser Tailnet login failed: ${t.message}")
                _state.update {
                    it.copy(embeddedState = EmbeddedTailnetState.Error(t.message ?: "浏览器授权失败"))
                }
            }
        }
    }

    fun cancelBrowserLogin() {
        loginJob?.cancel()
        loginJob = null
        val login = pendingLogin
        pendingLogin = null
        if (login != null) {
            runCatching { login.cancel() }
            runCatching { login.destroy() }
        }
        if (_state.value.embeddedState is EmbeddedTailnetState.SigningIn) {
            _state.update { it.copy(embeddedState = EmbeddedTailnetState.SignedOut) }
        }
    }

    fun loginWithAuthKey(authKey: String, controlUrl: String?) {
        val cleanKey = authKey.trim()
        if (cleanKey.isEmpty()) {
            _state.update { it.copy(embeddedState = EmbeddedTailnetState.Error("请输入有效的 Auth Key")) }
            return
        }
        cancelBrowserLogin()
        val normalizedControlUrl = controlUrl?.trim()?.takeIf { it.isNotEmpty() }
        val hostname = _state.value.hostname
        _state.update { it.copy(embeddedState = EmbeddedTailnetState.Connecting) }
        loginJob = scope.launch {
            try {
                val machineKey = tailnetGenerateMachineKey()
                val stateJson = tailnetLoginWithAuthKey(normalizedControlUrl, hostname, cleanKey, machineKey)
                persistEncryptedState(stateJson)
                val node = Tailnet.resume(stateJson)
                attachNode(node)
            } catch (t: Throwable) {
                Log.w(TAG, "AuthKey Tailnet login failed: ${t.message}")
                _state.update {
                    it.copy(embeddedState = EmbeddedTailnetState.Error(t.message ?: "Auth Key 登录失败"))
                }
            }
        }
    }

    fun logout() {
        cancelBrowserLogin()
        watchJob?.cancel()
        watchJob = null
        val node = activeNode
        activeNode = null
        scope.launch {
            if (node != null) {
                runCatching { node.logout() }
                runCatching { node.close() }
                runCatching { node.destroy() }
            }
            runCatching { stateFile.delete() }
            _state.update { it.copy(embeddedState = EmbeddedTailnetState.SignedOut) }
        }
    }

    suspend fun dial(
        identity: Identity,
        hostKey: String,
        allowDerp: Boolean,
    ): TransportConnection? {
        val node = activeNode ?: return null
        val conn = runCatching { node.dial(identity, hostKey, allowDerp) }.getOrNull() ?: return null
        return FfiConnectionWrapper(conn)
    }

    private fun attachNode(node: Tailnet) {
        watchJob?.cancel()
        activeNode?.let { old ->
            runCatching { old.close() }
            runCatching { old.destroy() }
        }
        activeNode = node
        publishStatus(node.status())
        watchJob = scope.launch {
            while (activeNode === node) {
                val next = runCatching { node.nextStatus() }.getOrNull() ?: break
                runCatching { node.stateJson() }.getOrNull()?.takeIf { it.isNotBlank() }?.let {
                    runCatching { persistEncryptedState(it) }
                }
                publishStatus(next)
            }
        }
    }

    private fun publishStatus(status: TailnetStatus) {
        val hostname = _state.value.hostname
        val next = if (status.connected) {
            EmbeddedTailnetState.Connected(
                account = status.account,
                ipv4 = status.ipv4,
                hostname = hostname,
                preferredDerp = status.preferredDerp.toInt(),
                peerCount = status.peerCount.toInt(),
                error = status.error,
            )
        } else if (status.error.isNotBlank()) {
            EmbeddedTailnetState.Error(status.error)
        } else {
            EmbeddedTailnetState.Connecting
        }
        _state.update { it.copy(embeddedState = next) }
    }

    private fun getOrCreateKey(): SecretKey {
        val ks = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        (ks.getKey(KEY_ALIAS, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        gen.init(
            KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build(),
        )
        return gen.generateKey()
    }

    private fun persistEncryptedState(stateJson: String) {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, getOrCreateKey())
        val ct = cipher.doFinal(stateJson.toByteArray(Charsets.UTF_8))
        val envelope = JSONObject()
            .put("iv", Base64.encodeToString(cipher.iv, Base64.NO_WRAP))
            .put("data", Base64.encodeToString(ct, Base64.NO_WRAP))
        val tmp = File(stateFile.parentFile, "${stateFile.name}.tmp")
        tmp.writeText(envelope.toString(), Charsets.UTF_8)
        if (!tmp.renameTo(stateFile)) {
            stateFile.writeText(envelope.toString(), Charsets.UTF_8)
            tmp.delete()
        }
    }

    private fun readEncryptedState(): String? {
        if (!stateFile.exists()) return null
        val envelope = JSONObject(stateFile.readText(Charsets.UTF_8))
        val iv = Base64.decode(envelope.getString("iv"), Base64.NO_WRAP)
        val data = Base64.decode(envelope.getString("data"), Base64.NO_WRAP)
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, getOrCreateKey(), GCMParameterSpec(128, iv))
        return String(cipher.doFinal(data), Charsets.UTF_8)
    }

    fun release() {
        cancelBrowserLogin()
        watchJob?.cancel()
        watchJob = null
        activeNode?.let { node ->
            runCatching { node.close() }
            runCatching { node.destroy() }
        }
        activeNode = null
        scope.cancel()
    }

    companion object {
        private const val TAG = "VeilTailnet"
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        private const val KEY_ALIAS = "veil_tailnet_state_key"
        private const val STATE_FILE_NAME = "veil_tailnet_state.enc"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
    }
}
