package com.veil.android.session

import com.veil.protocol.ControlRequest
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.launch
import uniffi.pinnace_ffi.Channel as FfiChannel
import uniffi.pinnace_ffi.Frame

/**
 * Single-writer FIFO frame sender with atomic monotonic epoch gating (TLA+ Invariant #2).
 *
 * Ensures control frames (`setDesktopMode`, `setAudioConfig`, `resizeDisplay`, `openApp`, etc.)
 * are transmitted strictly in enqueue order and drops stale items from superseded connections.
 */
class OrderedControlDispatcher(
    private val scope: CoroutineScope,
    private val onSendError: (epoch: Long, Throwable) -> Unit = { _, _ -> },
) {
    private data class OutboundItem(
        val epoch: Long,
        val frame: Frame,
    )

    private val lock = Any()
    private var attachedConnection: TransportConnection? = null
    private var attachedEpoch: Long = 0L
    private val queue = Channel<OutboundItem>(capacity = Channel.UNLIMITED)
    private var writerJob: Job? = null

    init {
        writerJob = scope.launch {
            for (item in queue) {
                val conn = synchronized(lock) {
                    if (item.epoch == attachedEpoch) attachedConnection else null
                } ?: continue
                try {
                    conn.send(item.frame)
                } catch (t: Throwable) {
                    val stillActive = synchronized(lock) { item.epoch == attachedEpoch && attachedConnection === conn }
                    if (stillActive) {
                        onSendError(item.epoch, t)
                    }
                }
            }
        }
    }

    /** Atomically attaches [connection] only when [epoch] strictly advances [attachedEpoch]. */
    fun attach(connection: TransportConnection, epoch: Long): Boolean = synchronized(lock) {
        if (epoch <= attachedEpoch) return false
        attachedConnection = connection
        attachedEpoch = epoch
        true
    }

    /** Atomically detaches only when `attachedEpoch <= maxEpoch`, advancing the barrier to prevent reuse. */
    fun detach(maxEpoch: Long) {
        synchronized(lock) {
            if (attachedEpoch <= maxEpoch) {
                attachedConnection = null
                attachedEpoch = maxOf(attachedEpoch, maxEpoch)
            }
        }
    }

    fun currentEpoch(): Long = synchronized(lock) { attachedEpoch }

    fun enqueueControl(request: ControlRequest, epoch: Long): Boolean =
        enqueueFrame(Frame(FfiChannel.CONTROL, request.encode(), 0u), epoch)

    fun enqueueFrame(frame: Frame, epoch: Long): Boolean {
        val allowed = synchronized(lock) { attachedConnection != null && epoch == attachedEpoch }
        if (!allowed) return false
        return queue.trySend(OutboundItem(epoch, frame)).isSuccess
    }

    fun close() {
        synchronized(lock) {
            attachedConnection = null
        }
        queue.close()
        writerJob?.cancel()
        writerJob = null
    }
}
