package com.veil.android.network

import android.content.Context
import android.util.Log
import androidx.compose.runtime.Immutable
import com.veil.android.BuildConfig
import com.veil.android.session.FfiConnectionWrapper
import com.veil.android.session.TransportConnection
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import uniffi.pinnace_ffi.IceAgent
import uniffi.pinnace_ffi.IceServer
import uniffi.pinnace_ffi.Identity
import java.net.URI

enum class CloudflareAuthKind {
    NONE,
    OAUTH,
    API_TOKEN,
}

@Immutable
data class CloudflareUiState(
    val isOAuthConfigured: Boolean = false,
    val authKind: CloudflareAuthKind = CloudflareAuthKind.NONE,
    val authenticatingKind: CloudflareAuthKind? = null,
    val isRefreshing: Boolean = false,
    val accounts: List<CloudflareAccount> = emptyList(),
    val account: CloudflareAccount? = null,
    val mailbox: CloudflareMailbox? = null,
    val hasMailbox: Boolean = false,
    val hosts: List<CloudflareDiscoveredHost> = emptyList(),
    val usage: CloudflareUsage? = null,
    val usageLastFetchedAtMs: Long? = null,
    val usageError: String? = null,
    val lastError: String? = null,
    val paysForWorkers: Boolean = false,
) {
    val isSignedIn: Boolean get() = authKind != CloudflareAuthKind.NONE
    val isAuthenticating: Boolean get() = authenticatingKind != null

    val settingsSummaryText: String
        get() = when {
            !isSignedIn -> "未登录"
            hasMailbox && hosts.isNotEmpty() -> "已就绪 · ${hosts.count()} 台 Mac"
            hasMailbox -> account?.name ?: "已连接"
            account != null -> "待创建信箱"
            else -> "已配置"
        }
}

/** Injectable ICE session wrapper enabling JVM unit tests without `libpinnace_ffi.so`. */
interface CloudflareIceAgent {
    suspend fun candidates(): List<String>
    suspend fun credentials(): Pair<String, String>
    suspend fun mapping(): SignalMapping
    suspend fun addRemote(candidates: List<String>, mapping: SignalMapping)
    suspend fun dial(identity: Identity, remoteUfrag: String, remotePwd: String, hostKey: String): TransportConnection
    fun close()
}

interface CloudflareIceFactory {
    suspend fun gather(servers: List<IceServer>): CloudflareIceAgent
}

private class FfiIceAgentWrapper(private val inner: IceAgent) : CloudflareIceAgent {
    override suspend fun candidates(): List<String> = inner.candidates()
    override suspend fun credentials(): Pair<String, String> {
        val creds = inner.credentials()
        return creds.ufrag to creds.pwd
    }
    override suspend fun mapping(): SignalMapping = SignalMapping.fromFfi(inner.mapping())
    override suspend fun addRemote(candidates: List<String>, mapping: SignalMapping) {
        inner.addRemote(candidates, mapping.toFfi())
    }
    override suspend fun dial(
        identity: Identity,
        remoteUfrag: String,
        remotePwd: String,
        hostKey: String,
    ): TransportConnection = FfiConnectionWrapper(inner.dial(identity, remoteUfrag, remotePwd, hostKey))

    override fun close() {
        runCatching { inner.close() }
        runCatching { inner.destroy() }
    }
}

object FfiCloudflareIceFactory : CloudflareIceFactory {
    override suspend fun gather(servers: List<IceServer>): CloudflareIceAgent =
        FfiIceAgentWrapper(IceAgent.gather(servers))
}

/**
 * Manages Cloudflare remote access (`v0.1.4` §11) aligned 1:1 with iOS `CloudflareRemoteService`:
 * - OAuth 2.0 Authorization Code + PKCE S256 (with encrypted pending state across process death)
 * - Scoped API Token fallback (`Account Settings:Read` + `D1:Edit`)
 * - Mutex-guarded rotating refresh token renewal
 * - Shared `"pinnace"` D1 mailbox discovery, `AccountHost` listing, and `CloudflareUsage` analytics
 * - ICE / Realtime TURN-over-TLS signaling and dialing
 */
class CloudflareRemoteService(
    rawClientId: String = BuildConfig.CLOUDFLARE_CLIENT_ID,
    rawRedirectUrl: String = BuildConfig.CLOUDFLARE_REDIRECT_URL,
    private val store: CloudflareCredentialStore,
    private val httpClient: CloudflareHttpClient = DefaultCloudflareHttpClient,
    private val iceFactory: CloudflareIceFactory = FfiCloudflareIceFactory,
    private val cachedConnector: (suspend (Identity, String) -> TransportConnection?)? = { identity, hostKey ->
        runCatching { FfiConnectionWrapper(uniffi.pinnace_ffi.connectCached(identity, hostKey)) }.getOrNull()
    },
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO),
    private val clockMs: () -> Long = { System.currentTimeMillis() },
    startAutoRefresh: Boolean = true,
) {
    constructor(context: Context) : this(
        rawClientId = BuildConfig.CLOUDFLARE_CLIENT_ID,
        rawRedirectUrl = BuildConfig.CLOUDFLARE_REDIRECT_URL,
        store = AndroidKeyStoreCloudflareStore(context.applicationContext),
    )

    val oauthClientId: String = normalizeBuildSetting(rawClientId)
    val oauthRedirectUrl: String? = normalizeRedirectUrl(rawRedirectUrl)
    val isOAuthConfigured: Boolean = oauthClientId.isNotEmpty() && oauthRedirectUrl != null

    private val _state = MutableStateFlow(
        CloudflareUiState(
            isOAuthConfigured = isOAuthConfigured,
            paysForWorkers = store.readBoolPref(PREF_PAYS_FOR_WORKERS, default = false),
        ),
    )
    val state: StateFlow<CloudflareUiState> = _state.asStateFlow()

    private val oauth: CloudflareOAuth? = if (isOAuthConfigured) {
        CloudflareOAuth(oauthClientId, CloudflareOAuth.CLIENT_SCOPES, httpClient, clockMs)
    } else null

    private val refreshMutex = Mutex()
    @Volatile private var authEpoch: Long = 0L
    @Volatile private var cachedTokens: CloudflareTokens? = null
    @Volatile private var staticApiToken: String? = null
    @Volatile private var pendingOAuth: CloudflarePendingOAuth? = null

    init {
        restorePersistedState()
        if (startAutoRefresh && _state.value.isSignedIn) {
            scope.launch { refreshAll(forceUsage = false) }
        }
    }

    fun hostForKey(hostKey: String): CloudflareDiscoveredHost? {
        val norm = hostKey.trim().lowercase()
        return _state.value.hosts.firstOrNull { it.key.trim().lowercase() == norm }
    }

    fun addressesForKey(hostKey: String): List<String> =
        hostForKey(hostKey)?.cappedAddresses.orEmpty()

    /** Begins OAuth PKCE S256 sign-in and returns the Cloudflare authorize URL to open in browser. */
    fun beginOAuthSignIn(): String? {
        val activeOAuth = oauth
        val redirectUrl = oauthRedirectUrl
        if (!isOAuthConfigured || activeOAuth == null || redirectUrl == null) {
            _state.update {
                it.copy(lastError = "当前构建未配置 Cloudflare OAuth 客户端与 HTTPS 回调地址，请使用下方的 API 令牌登录。")
            }
            return null
        }
        val verifier = CloudflareOAuth.randomString()
        val stateToken = CloudflareOAuth.randomString()
        val pending = CloudflarePendingOAuth(
            state = stateToken,
            verifier = verifier,
            redirectUrl = redirectUrl,
            createdAtMs = clockMs(),
        )
        pendingOAuth = pending
        store.writeBlob(BLOB_PENDING_OAUTH, pending.toJsonString().toByteArray(Charsets.UTF_8))
        _state.update {
            it.copy(
                authenticatingKind = CloudflareAuthKind.OAUTH,
                lastError = null,
                usageError = null,
            )
        }
        val challenge = CloudflareOAuth.challenge(verifier)
        return activeOAuth.buildAuthorizeUrl(redirectUrl, challenge, stateToken)
    }

    fun cancelOAuthSignIn() {
        pendingOAuth = null
        store.deleteBlob(BLOB_PENDING_OAUTH)
        _state.update {
            if (it.authenticatingKind == CloudflareAuthKind.OAUTH) {
                it.copy(authenticatingKind = null)
            } else it
        }
    }

    /**
     * Handles `veil://cloudflare/callback?code=...&state=...`.
     * Returns `true` if the URI matched the Cloudflare callback route (even if validation failed).
     */
    suspend fun handleOAuthCallback(callbackUri: String): Boolean {
        if (!CloudflareOAuth.isExpectedCallbackUri(callbackUri)) return false
        val activeOAuth = oauth
        if (activeOAuth == null) {
            _state.update {
                it.copy(
                    authenticatingKind = null,
                    lastError = "当前构建未配置 Cloudflare OAuth 客户端，请使用 API 令牌登录。",
                )
            }
            return true
        }
        val pending = pendingOAuth ?: store.readBlob(BLOB_PENDING_OAUTH)
            ?.let { CloudflarePendingOAuth.fromJsonOrNull(String(it, Charsets.UTF_8)) }
        pendingOAuth = null
        store.deleteBlob(BLOB_PENDING_OAUTH)

        if (pending == null || pending.isExpired(clockMs())) {
            _state.update {
                it.copy(
                    authenticatingKind = null,
                    lastError = "Cloudflare 登录会话已过期，请重新点击登录。",
                )
            }
            return true
        }

        _state.update { it.copy(authenticatingKind = CloudflareAuthKind.OAUTH, lastError = null) }
        try {
            val code = CloudflareOAuth.parseAndValidateCallback(callbackUri, pending.state)
            val tokens = activeOAuth.exchangeCode(code, pending.redirectUrl, pending.verifier)
            authEpoch++
            cachedTokens = tokens
            staticApiToken = null
            store.writeBlob(BLOB_OAUTH_TOKENS, tokens.toJsonString().toByteArray(Charsets.UTF_8))
            store.deleteBlob(BLOB_API_TOKEN)
            store.deleteBlob(BLOB_MAILBOX)
            store.writePref(PREF_SELECTED_ACCOUNT_ID, null)
            _state.update {
                it.copy(
                    authKind = CloudflareAuthKind.OAUTH,
                    authenticatingKind = null,
                    accounts = emptyList(),
                    account = null,
                    mailbox = null,
                    hasMailbox = false,
                    hosts = emptyList(),
                    usage = null,
                    usageLastFetchedAtMs = null,
                    usageError = null,
                    lastError = null,
                )
            }
            Log.i(TAG, "Cloudflare OAuth sign-in succeeded")
            refreshAll(forceUsage = true)
        } catch (ce: CancellationException) {
            _state.update { it.copy(authenticatingKind = null) }
            throw ce
        } catch (cf: CloudflareException) {
            val message = if (cf is CloudflareException.Denied && cf.reason == "access_denied") {
                "您已取消 Cloudflare 授权。"
            } else {
                cf.message ?: "Cloudflare 授权失败"
            }
            Log.w(TAG, "Cloudflare OAuth callback rejected: $message")
            _state.update { it.copy(authenticatingKind = null, lastError = message) }
        } catch (t: Throwable) {
            Log.w(TAG, "Cloudflare OAuth exchange failed: ${t.message}")
            _state.update {
                it.copy(
                    authenticatingKind = null,
                    lastError = t.message ?: "Cloudflare 登录失败",
                )
            }
        }
        return true
    }

    suspend fun signInWithApiToken(rawToken: String) {
        val trimmed = rawToken.trim()
        if (trimmed.isEmpty()) {
            _state.update { it.copy(lastError = "请输入 Cloudflare API 令牌。") }
            return
        }
        if (_state.value.isAuthenticating) return

        _state.update {
            it.copy(
                authenticatingKind = CloudflareAuthKind.API_TOKEN,
                lastError = null,
                usageError = null,
            )
        }
        try {
            val api = CloudflareApi(trimmed, httpClient)
            val accounts = api.accounts()
            val first = accounts.firstOrNull() ?: throw CloudflareException.NoAccount
            authEpoch++
            store.writeBlob(BLOB_API_TOKEN, trimmed.toByteArray(Charsets.UTF_8))
            store.deleteBlob(BLOB_OAUTH_TOKENS)
            store.deleteBlob(BLOB_MAILBOX)
            store.writePref(PREF_SELECTED_ACCOUNT_ID, null)
            cachedTokens = null
            staticApiToken = trimmed
            _state.update {
                it.copy(
                    authKind = CloudflareAuthKind.API_TOKEN,
                    authenticatingKind = null,
                    accounts = accounts,
                    account = first,
                    mailbox = null,
                    hasMailbox = false,
                    hosts = emptyList(),
                    usage = null,
                    usageLastFetchedAtMs = null,
                    lastError = null,
                )
            }
            Log.i(TAG, "Cloudflare API token sign-in succeeded accounts=${accounts.size}")
            refreshAll(forceUsage = true)
        } catch (ce: CancellationException) {
            _state.update { it.copy(authenticatingKind = null) }
            throw ce
        } catch (t: Throwable) {
            Log.w(TAG, "Cloudflare API token sign-in failed: ${t.message}")
            _state.update {
                it.copy(
                    authenticatingKind = null,
                    lastError = t.message ?: "API 令牌验证失败",
                )
            }
        }
    }

    suspend fun signOut() {
        val previousTokens = cachedTokens
        val activeOAuth = oauth
        authEpoch++
        cachedTokens = null
        staticApiToken = null
        pendingOAuth = null
        store.deleteBlob(BLOB_OAUTH_TOKENS)
        store.deleteBlob(BLOB_API_TOKEN)
        store.deleteBlob(BLOB_MAILBOX)
        store.deleteBlob(BLOB_PENDING_OAUTH)
        store.writePref(PREF_SELECTED_ACCOUNT_ID, null)
        _state.update {
            CloudflareUiState(
                isOAuthConfigured = isOAuthConfigured,
                paysForWorkers = it.paysForWorkers,
            )
        }
        if (previousTokens != null && activeOAuth != null) {
            runCatching { activeOAuth.revoke(previousTokens) }
        }
    }

    fun setPaysForWorkers(enabled: Boolean) {
        store.writeBoolPref(PREF_PAYS_FOR_WORKERS, enabled)
        _state.update { it.copy(paysForWorkers = enabled) }
    }

    suspend fun selectAccount(target: CloudflareAccount) {
        val cur = _state.value
        if (!cur.isSignedIn || target.id == cur.account?.id) return
        store.writePref(PREF_SELECTED_ACCOUNT_ID, target.id)
        store.deleteBlob(BLOB_MAILBOX)
        _state.update {
            it.copy(
                account = target,
                mailbox = null,
                hasMailbox = false,
                hosts = emptyList(),
                usage = null,
                usageLastFetchedAtMs = null,
                usageError = null,
            )
        }
        refreshAll(forceUsage = true)
    }

    suspend fun refreshAll(forceUsage: Boolean = true) {
        if (!_state.value.isSignedIn || _state.value.isRefreshing) return
        _state.update { it.copy(isRefreshing = true, lastError = null) }
        try {
            val api = activeApi()
            val fetchedAccounts = api.accounts()
            if (fetchedAccounts.isEmpty()) throw CloudflareException.NoAccount

            val explicitAccountId = store.readPref(PREF_SELECTED_ACCOUNT_ID)
            val cachedMailbox = _state.value.mailbox
            val resolvedAccount: CloudflareAccount
            val foundMailbox: CloudflareMailbox?

            if (explicitAccountId != null) {
                val chosen = fetchedAccounts.firstOrNull { it.id == explicitAccountId } ?: fetchedAccounts.first()
                resolvedAccount = chosen
                foundMailbox = if (cachedMailbox?.account?.id == chosen.id) cachedMailbox else api.findMailbox(chosen)
            } else if (cachedMailbox != null && fetchedAccounts.any { it.id == cachedMailbox.account.id }) {
                resolvedAccount = fetchedAccounts.first { it.id == cachedMailbox.account.id }
                foundMailbox = cachedMailbox
            } else {
                val discovered = discoverMailbox(fetchedAccounts, api)
                resolvedAccount = discovered?.account ?: fetchedAccounts.first()
                foundMailbox = discovered
            }

            var finalMailbox = foundMailbox
            var finalHosts: List<CloudflareDiscoveredHost> = emptyList()
            if (foundMailbox != null) {
                store.writeBlob(BLOB_MAILBOX, foundMailbox.toJsonString().toByteArray(Charsets.UTF_8))
                try {
                    finalHosts = api.fetchHosts(foundMailbox)
                } catch (_: Throwable) {
                    val refreshed = api.findMailbox(resolvedAccount)
                    if (refreshed != null) {
                        finalMailbox = refreshed
                        store.writeBlob(BLOB_MAILBOX, refreshed.toJsonString().toByteArray(Charsets.UTF_8))
                        finalHosts = api.fetchHosts(refreshed)
                    } else {
                        finalMailbox = null
                        store.deleteBlob(BLOB_MAILBOX)
                    }
                }
            } else {
                store.deleteBlob(BLOB_MAILBOX)
            }

            _state.update {
                it.copy(
                    accounts = fetchedAccounts,
                    account = finalMailbox?.account ?: resolvedAccount,
                    mailbox = finalMailbox,
                    hasMailbox = finalMailbox != null,
                    hosts = finalHosts,
                )
            }
            Log.i(TAG, "Cloudflare D1 refresh hasMailbox=${finalMailbox != null} hosts=${finalHosts.size}")

            val lastUsageMs = _state.value.usageLastFetchedAtMs
            val shouldFetchUsage = forceUsage || lastUsageMs == null || (clockMs() - lastUsageMs >= 60_000L)
            if (shouldFetchUsage) {
                try {
                    val usage = api.fetchUsage(resolvedAccount, clockMs())
                    _state.update {
                        it.copy(
                            usage = usage,
                            usageLastFetchedAtMs = clockMs(),
                            usageError = null,
                        )
                    }
                } catch (_: Throwable) {
                    val hint = if (_state.value.authKind == CloudflareAuthKind.OAUTH) {
                        "当前 OAuth 授权采用最小连接权限，未包含用量统计（Account Analytics:Read），不影响远程连接。"
                    } else {
                        "未能读取用量统计（需 Account Analytics:Read 权限）。"
                    }
                    _state.update { it.copy(usage = null, usageError = hint) }
                }
            }
        } catch (ce: CancellationException) {
            throw ce
        } catch (expired: CloudflareException.SignInExpired) {
            signOut()
            _state.update { it.copy(lastError = expired.message) }
        } catch (t: Throwable) {
            _state.update { it.copy(lastError = t.message ?: "刷新失败") }
        } finally {
            _state.update { it.copy(isRefreshing = false) }
        }
    }

    /**
     * Connects to [hostKey] via Cloudflare D1 signaling + ICE P2P or Realtime TURN-over-TLS relay.
     * When [forceRelay] is `true` (debug-only E2E verification), cached QUIC reuse is bypassed and
     * both local offered candidates and remote answer candidates are filtered to `typ relay`.
     */
    suspend fun dial(
        identity: Identity,
        hostKey: String,
        forceRelay: Boolean = false,
    ): TransportConnection? {
        if (!_state.value.isSignedIn) return null
        val trimmedKey = hostKey.trim().lowercase()
        if (trimmedKey.isEmpty()) return null
        val hostPrefix = trimmedKey.take(8)

        if (!forceRelay) {
            val cached = runCatching { cachedConnector?.invoke(identity, trimmedKey) }.getOrNull()
            if (cached != null) {
                Log.i(TAG, "Cloudflare reused cached QUIC path hostPrefix=$hostPrefix path=${cached.pathKind}")
                return cached
            }
        }

        val api = activeApi()
        val mailbox = resolveActiveMailbox(api)
            ?: throw CloudflareException.Denied("未找到 Cloudflare D1 信箱（pinnace），请先在 Mac 端开启远程连接。")

        val rawServers = api.fetchIceServers(mailbox, trimmedKey)
        if (rawServers.isEmpty()) {
            Log.w(TAG, "Cloudflare D1 host has no iceServers hostPrefix=$hostPrefix")
            throw CloudflareException.Denied("该 Mac 尚未开启 Cloudflare 远程连接或未注册 ICE 节点。")
        }

        val servers = prepareIceServers(rawServers, forceRelay)
        val redacted = servers.flatMap { it.urls }.joinToString(",") { redactIceServerUrl(it) }
        Log.i(TAG, "Cloudflare D1 iceServers loaded hostPrefix=$hostPrefix forceRelay=$forceRelay count=${servers.size} urls=$redacted")

        val flatServers = flattenIceServers(servers)
        val agent = iceFactory.gather(flatServers)
        try {
            val gatheredCandidates = agent.candidates()
            val (ufrag, pwd) = agent.credentials()
            val mapping = agent.mapping()
            val localCandidates = if (forceRelay) {
                gatheredCandidates.filter { it.contains(" typ relay") }
            } else {
                gatheredCandidates
            }
            Log.i(
                TAG,
                "Cloudflare ICE gather complete hostPrefix=$hostPrefix forceRelay=$forceRelay " +
                    "raw=${summarizeCandidates(gatheredCandidates)} sent=${summarizeCandidates(localCandidates)} nat=${mapping.wireValue}",
            )
            if (forceRelay && localCandidates.isEmpty()) {
                throw CloudflareException.Denied("强制 TURN 中继失败：未收集到 relay 候选地址。")
            }

            val attempt = SignalBody.newAttempt()
            val ownKey = identity.key().trim().lowercase()
            val offer = SignalBody.Offer(
                SignalIce(
                    attempt = attempt,
                    ufrag = ufrag,
                    pwd = pwd,
                    candidates = localCandidates,
                    nat = mapping,
                ),
            )
            api.sendSignal(mailbox, offer, sender = ownKey, recipient = trimmedKey)
            Log.i(TAG, "Cloudflare D1 offer sent hostPrefix=$hostPrefix attemptPrefix=${attempt.take(8)}")

            val deadlineMs = clockMs() + ANSWER_TIMEOUT_MS
            var polls = 0
            var matchedAnswer: SignalIce? = null
            while (clockMs() < deadlineMs) {
                val signals = api.takeSignals(mailbox, recipient = ownKey)
                for (sig in signals) {
                    if (!sig.sender.equals(trimmedKey, ignoreCase = true)) continue
                    val body = sig.content
                    if (body is SignalBody.Answer && body.ice.attempt == attempt) {
                        matchedAnswer = body.ice
                        break
                    }
                }
                if (matchedAnswer != null) break
                polls++
                delay(if (polls < 8) 350L else 750L)
            }

            val answer = matchedAnswer
                ?: throw CloudflareException.Denied("Cloudflare 远程信令应答超时，请确认 Mac 在线且已开启远程连接。")

            val remoteCandidates = if (forceRelay) {
                answer.candidates.filter { it.contains(" typ relay") }
            } else {
                answer.candidates
            }
            Log.i(
                TAG,
                "Cloudflare D1 answer received hostPrefix=$hostPrefix polls=$polls " +
                    "raw=${summarizeCandidates(answer.candidates)} used=${summarizeCandidates(remoteCandidates)} nat=${answer.nat.wireValue}",
            )
            if (forceRelay && remoteCandidates.isEmpty()) {
                throw CloudflareException.Denied("强制 TURN 中继失败：Mac 端未返回 relay 候选地址。")
            }

            agent.addRemote(remoteCandidates, answer.nat)
            val conn = agent.dial(identity, answer.ufrag, answer.pwd, trimmedKey)
            Log.i(
                TAG,
                "Cloudflare ICE connected hostPrefix=$hostPrefix carrier=${conn.carrier} path=${conn.pathKind} rttMs=${conn.rttMs()}",
            )
            return conn
        } catch (t: Throwable) {
            agent.close()
            Log.w(TAG, "Cloudflare dial failed hostPrefix=$hostPrefix error=${t.message}")
            throw t
        }
    }

    private suspend fun resolveActiveMailbox(api: CloudflareApi): CloudflareMailbox? {
        _state.value.mailbox?.let { return it }
        val accounts = api.accounts()
        if (accounts.isEmpty()) throw CloudflareException.NoAccount
        val preferredId = store.readPref(PREF_SELECTED_ACCOUNT_ID) ?: _state.value.account?.id
        val found = if (preferredId != null) {
            val target = accounts.firstOrNull { it.id == preferredId }
            if (target != null) api.findMailbox(target) else discoverMailbox(accounts, api)
        } else {
            discoverMailbox(accounts, api)
        }
        if (found != null) {
            store.writeBlob(BLOB_MAILBOX, found.toJsonString().toByteArray(Charsets.UTF_8))
            _state.update {
                it.copy(
                    accounts = accounts,
                    account = found.account,
                    mailbox = found,
                    hasMailbox = true,
                )
            }
        }
        return found
    }

    private suspend fun discoverMailbox(
        accounts: List<CloudflareAccount>,
        api: CloudflareApi,
    ): CloudflareMailbox? {
        for (account in accounts) {
            val found = api.findMailbox(account)
            if (found != null) return found
        }
        return null
    }

    private suspend fun activeApi(): CloudflareApi {
        return when (_state.value.authKind) {
            CloudflareAuthKind.API_TOKEN -> {
                val token = staticApiToken?.takeIf { it.isNotBlank() }
                    ?: throw CloudflareException.SignInExpired("本地令牌缺失")
                CloudflareApi(token, httpClient)
            }
            CloudflareAuthKind.OAUTH -> refreshMutex.withLock {
                val activeOAuth = oauth ?: throw CloudflareException.SignInExpired("OAuth 配置缺失")
                val current = cachedTokens ?: throw CloudflareException.SignInExpired("本地会话缺失")
                if (current.expiryEpochMs > clockMs() + 60_000L) {
                    return@withLock CloudflareApi(current.accessToken, httpClient)
                }
                val epochBefore = authEpoch
                val fresh = try {
                    activeOAuth.refresh(current)
                } catch (cf: CloudflareException) {
                    throw CloudflareException.SignInExpired(cf.message ?: "刷新失败")
                }
                if (authEpoch == epochBefore) {
                    cachedTokens = fresh
                    store.writeBlob(BLOB_OAUTH_TOKENS, fresh.toJsonString().toByteArray(Charsets.UTF_8))
                }
                CloudflareApi(fresh.accessToken, httpClient)
            }
            CloudflareAuthKind.NONE -> throw CloudflareException.SignInExpired("未登录 Cloudflare")
        }
    }

    private fun restorePersistedState() {
        val pendingBytes = store.readBlob(BLOB_PENDING_OAUTH)
        if (pendingBytes != null) {
            val restored = CloudflarePendingOAuth.fromJsonOrNull(String(pendingBytes, Charsets.UTF_8))
            if (restored != null && !restored.isExpired(clockMs())) {
                pendingOAuth = restored
            } else {
                store.deleteBlob(BLOB_PENDING_OAUTH)
            }
        }

        val tokenBytes = if (isOAuthConfigured) store.readBlob(BLOB_OAUTH_TOKENS) else null
        val oauthTokens = tokenBytes?.let { CloudflareTokens.fromJsonOrNull(String(it, Charsets.UTF_8)) }
        val apiToken = store.readBlob(BLOB_API_TOKEN)
            ?.let { String(it, Charsets.UTF_8).trim().takeIf(String::isNotEmpty) }

        val kind = when {
            oauthTokens != null -> {
                cachedTokens = oauthTokens
                CloudflareAuthKind.OAUTH
            }
            apiToken != null -> {
                staticApiToken = apiToken
                CloudflareAuthKind.API_TOKEN
            }
            else -> CloudflareAuthKind.NONE
        }

        val mailbox = if (kind != CloudflareAuthKind.NONE) {
            store.readBlob(BLOB_MAILBOX)?.let { CloudflareMailbox.fromJsonOrNull(String(it, Charsets.UTF_8)) }
        } else null

        _state.update {
            it.copy(
                authKind = kind,
                mailbox = mailbox,
                account = mailbox?.account,
                hasMailbox = mailbox != null,
            )
        }
    }

    fun release() {
        scope.cancel()
    }

    companion object {
        private const val TAG = "VeilCloudflare"
        private const val BLOB_OAUTH_TOKENS = "cf_oauth_tokens"
        private const val BLOB_API_TOKEN = "cf_api_token"
        private const val BLOB_MAILBOX = "cf_mailbox"
        private const val BLOB_PENDING_OAUTH = "cf_pending_oauth"
        private const val PREF_SELECTED_ACCOUNT_ID = "selected_account_id"
        private const val PREF_PAYS_FOR_WORKERS = "pays_for_workers"
        private const val ANSWER_TIMEOUT_MS = 60_000L

        internal fun normalizeBuildSetting(raw: String?): String {
            val trimmed = raw?.trim().orEmpty()
            if (trimmed.isEmpty()) return ""
            if (trimmed.startsWith("$(") && trimmed.endsWith(")")) return ""
            if (trimmed.startsWith("\${") && trimmed.endsWith("}")) return ""
            return trimmed
        }

        internal fun normalizeRedirectUrl(raw: String?): String? {
            val trimmed = normalizeBuildSetting(raw)
            if (trimmed.isEmpty()) return null
            val uri = runCatching { URI(trimmed) }.getOrNull() ?: return null
            val scheme = uri.scheme?.lowercase() ?: return null
            if (scheme != "https" && scheme != "http") return null
            if (uri.host.isNullOrBlank()) return null
            return trimmed
        }

        internal fun prepareIceServers(
            rawServers: List<IceServerEntry>,
            forceRelay: Boolean,
        ): List<IceServerEntry> {
            if (forceRelay) {
                val turns = rawServers.mapNotNull { entry ->
                    val tlsUrls = entry.urls.filter { it.lowercase().startsWith("turns:") }
                    if (tlsUrls.isNotEmpty()) entry.copy(urls = tlsUrls) else null
                }
                if (turns.isNotEmpty()) return turns
                val allTurn = rawServers.mapNotNull { entry ->
                    val turnUrls = entry.urls.filter {
                        val lower = it.lowercase()
                        lower.startsWith("turn:") || lower.startsWith("turns:")
                    }
                    if (turnUrls.isNotEmpty()) entry.copy(urls = turnUrls) else null
                }
                return if (allTurn.isNotEmpty()) allTurn else rawServers
            }

            val hasStun = rawServers.any { entry ->
                entry.urls.any { it.lowercase().startsWith("stun:") }
            }
            return if (hasStun) rawServers else listOf(StunServers.ENTRY) + rawServers
        }

        internal fun flattenIceServers(servers: List<IceServerEntry>): List<IceServer> =
            servers.flatMap { entry ->
                entry.urls.mapNotNull { rawUrl ->
                    val clean = rawUrl.trim()
                    if (clean.isEmpty()) null else IceServer(
                        url = clean,
                        username = entry.username.orEmpty(),
                        credential = entry.credential.orEmpty(),
                    )
                }
            }

        internal fun redactIceServerUrl(raw: String): String {
            val trimmed = raw.trim()
            if (trimmed.isEmpty()) return ""
            val colon = trimmed.indexOf(':')
            val at = trimmed.indexOf('@')
            val withoutUser = if (colon >= 0 && at > colon) {
                trimmed.substring(0, colon + 1) + trimmed.substring(at + 1)
            } else trimmed
            val q = withoutUser.indexOf('?')
            return if (q >= 0) {
                val base = withoutUser.substring(0, q)
                val transport = withoutUser.substring(q + 1)
                    .split('&')
                    .firstOrNull { it.lowercase().startsWith("transport=") }
                if (transport != null) "$base?$transport" else base
            } else withoutUser
        }

        internal fun summarizeCandidates(candidates: List<String>): String {
            var host = 0
            var srflx = 0
            var prflx = 0
            var relay = 0
            var other = 0
            candidates.forEach { c ->
                when {
                    c.contains(" typ host") -> host++
                    c.contains(" typ srflx") -> srflx++
                    c.contains(" typ prflx") -> prflx++
                    c.contains(" typ relay") -> relay++
                    else -> other++
                }
            }
            return "(total=${candidates.size},host=$host,srflx=$srflx,prflx=$prflx,relay=$relay,other=$other)"
        }
    }
}
