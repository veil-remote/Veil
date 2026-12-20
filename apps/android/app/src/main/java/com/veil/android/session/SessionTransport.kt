package com.veil.android.session

import uniffi.pinnace_ffi.Carrier
import uniffi.pinnace_ffi.Connection
import uniffi.pinnace_ffi.Frame
import uniffi.pinnace_ffi.Identity
import uniffi.pinnace_ffi.PathKind

/**
 * Abstract connection boundary enabling unit testing of [VeilSessionClient] without live sockets.
 */
interface TransportConnection {
    val carrier: Carrier
    val pathKind: PathKind
    val isPostQuantum: Boolean
    fun rttMs(): UInt
    fun peerKey(): String
    fun peerIp(): String
    suspend fun send(frame: Frame)
    suspend fun recv(): Frame
    fun enterSession()
    fun close()
}

interface SessionTransport {
    suspend fun connect(
        identity: Identity,
        host: String,
        port: Int,
        hostKey: String?,
    ): TransportConnection

    suspend fun connectCached(
        identity: Identity,
        hostKey: String,
    ): TransportConnection
}

class FfiConnectionWrapper(private val inner: Connection) : TransportConnection {
    override val carrier: Carrier get() = inner.carrier()
    override val pathKind: PathKind get() = inner.pathKind()
    override val isPostQuantum: Boolean get() = inner.isPostQuantum()
    override fun rttMs(): UInt = inner.rttMs()
    override fun peerKey(): String = inner.peerKey()
    override fun peerIp(): String = inner.peerIp()
    override suspend fun send(frame: Frame) = inner.send(frame)
    override suspend fun recv(): Frame = inner.recv()
    override fun enterSession() = inner.enterSession()
    override fun close() {
        runCatching { inner.close() }
        runCatching { inner.destroy() }
    }
}

object FfiSessionTransport : SessionTransport {
    override suspend fun connect(
        identity: Identity,
        host: String,
        port: Int,
        hostKey: String?,
    ): TransportConnection = FfiConnectionWrapper(
        uniffi.pinnace_ffi.connect(identity, host, port.toUShort(), hostKey),
    )

    override suspend fun connectCached(
        identity: Identity,
        hostKey: String,
    ): TransportConnection = FfiConnectionWrapper(
        uniffi.pinnace_ffi.connectCached(identity, hostKey),
    )
}
