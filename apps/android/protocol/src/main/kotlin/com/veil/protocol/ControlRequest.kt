package com.veil.protocol

/**
 * Client -> host control messages on [RelayChannel.CONTROL] (`Protocol/v1.md` §5.1).
 * Cases 50 and 51 are intentionally reserved and rejected on decode.
 */
sealed interface ControlRequest {
    data class RequestCode(val client: ClientInfo) : ControlRequest

    data class PasskeyCommit(val round: Int, val commitment: ByteArray) : ControlRequest {
        override fun equals(other: Any?): Boolean =
            this === other || (other is PasskeyCommit && round == other.round && commitment.contentEquals(other.commitment))

        override fun hashCode(): Int = 31 * round + commitment.contentHashCode()
    }

    data class PasskeyReveal(val round: Int, val nonce: ByteArray) : ControlRequest {
        override fun equals(other: Any?): Boolean =
            this === other || (other is PasskeyReveal && round == other.round && nonce.contentEquals(other.nonce))

        override fun hashCode(): Int = 31 * round + nonce.contentHashCode()
    }

    data class Authenticate(val password: String, val client: ClientInfo) : ControlRequest
    data object RequestPairing : ControlRequest
    data object FetchPreview : ControlRequest
    data class BeginSession(val options: SessionOptions, val role: SessionRole) : ControlRequest
    data object TakeControl : ControlRequest
    data class ResizeDisplay(val display: DisplaySize) : ControlRequest
    data object RequestKeyframe : ControlRequest
    data class SetMaxBitrate(val bitrate: Int) : ControlRequest
    data class SetFitsContent(val fits: Boolean) : ControlRequest
    data class Text(val text: String) : ControlRequest
    data object LeaveTextInput : ControlRequest
    data object FetchMenuBar : ControlRequest
    data class FetchMenu(val pid: Int, val index: Int) : ControlRequest
    data class PressMenuItem(val pid: Int, val path: List<Int>) : ControlRequest
    data object FetchTouchBar : ControlRequest
    data class PressTouchBarItem(val pid: Int, val path: List<Int>) : ControlRequest
    data class FetchLauncher(val cachedIcons: List<String>) : ControlRequest
    data class OpenApp(val path: String) : ControlRequest
    data class ShowWindow(val id: UInt, val pid: Int) : ControlRequest
    data class CloseWindow(val id: UInt, val pid: Int) : ControlRequest
    data class Unlock(val password: String) : ControlRequest
    data class SetAudio(val on: Boolean) : ControlRequest
    data class CaptureFailed(val reason: CaptureFailure) : ControlRequest
    data class FetchDockMenu(val path: String) : ControlRequest
    data class PressDockMenuItem(val path: String, val item: List<Int>) : ControlRequest
    data class SetTouchBarValue(val pid: Int, val path: List<Int>, val value: Double) : ControlRequest
    data object SubscribeWindowSettled : ControlRequest
    data object SubscribeClipboard : ControlRequest
    data object FetchClipboard : ControlRequest
    data class SetClipboard(val text: String) : ControlRequest
    data class SetMaxFPS(val fps: Int) : ControlRequest
    data class SetScale(val scale: Double) : ControlRequest
    data object SubscribeClipboardImage : ControlRequest
    data object FetchClipboardImage : ControlRequest
    data class SetClipboardImage(val image: ClipboardImageInfo) : ControlRequest
    data class FileTransferStart(val file: FileTransferInfo) : ControlRequest
    data class FileTransferFinish(val id: String, val sha256: String?) : ControlRequest
    data class FileTransferCancel(val id: String) : ControlRequest
    data object FetchHostFiles : ControlRequest
    data class RequestHostFile(val id: String) : ControlRequest
    data object SubscribeHostFiles : ControlRequest
    data object FetchHostFeatures : ControlRequest
    data object SubscribeAuthPrompts : ControlRequest
    data class AuthPromptRespond(val id: String, val approved: Boolean, val password: String?) : ControlRequest
    data class RestartManagedService(val service: ManagedServiceKind) : ControlRequest
    data object SubscribeCursorShape : ControlRequest
    data class SetDesktopMode(val mode: DesktopMode, val display: DisplaySize?) : ControlRequest
    data class SetAudioConfig(
        val profile: AudioProfile,
        val bitrate: Int?,
        val deliveryMode: AudioDeliveryMode? = null,
        val muteHostAudio: Boolean? = null,
    ) : ControlRequest

    /** Allowed connection phases for this request (`Protocol/v1.md` §5.1). */
    val phases: Set<RelayPhase>
        get() = when (this) {
            is RequestCode, is PasskeyCommit, is PasskeyReveal, is Authenticate -> ADMISSION_ONLY
            RequestPairing -> ADMISSION_OR_ADMITTED
            is BeginSession -> ADMITTED_ONLY
            FetchPreview -> ADMITTED_OR_SESSION
            else -> SESSION_ONLY
        }

    fun encode(): ByteArray = when (this) {
        is RequestCode -> CborEncoder.encodeMessage(0) { put(0, client.toCbor()) }
        is PasskeyCommit -> CborEncoder.encodeMessage(1) {
            put(0, round)
            put(1, commitment)
        }
        is PasskeyReveal -> CborEncoder.encodeMessage(2) {
            put(0, round)
            put(1, nonce)
        }
        is Authenticate -> CborEncoder.encodeMessage(3) {
            put(0, password)
            put(1, client.toCbor())
        }
        RequestPairing -> CborEncoder.encodeMessage(4)
        FetchPreview -> CborEncoder.encodeMessage(5)
        is BeginSession -> CborEncoder.encodeMessage(6) {
            put(0, options.toCbor())
            put(1, role.toCbor())
        }
        TakeControl -> CborEncoder.encodeMessage(7)
        is ResizeDisplay -> CborEncoder.encodeMessage(8) { put(0, display.toCbor()) }
        RequestKeyframe -> CborEncoder.encodeMessage(9)
        is SetMaxBitrate -> CborEncoder.encodeMessage(10) { put(0, bitrate) }
        is SetFitsContent -> CborEncoder.encodeMessage(11) { put(0, fits) }
        is Text -> CborEncoder.encodeMessage(12) { put(0, text) }
        LeaveTextInput -> CborEncoder.encodeMessage(13)
        FetchMenuBar -> CborEncoder.encodeMessage(14)
        is FetchMenu -> CborEncoder.encodeMessage(15) {
            put(0, pid)
            put(1, index)
        }
        is PressMenuItem -> CborEncoder.encodeMessage(16) {
            put(0, pid)
            put(1, path.map(Int::toCborInt))
        }
        FetchTouchBar -> CborEncoder.encodeMessage(17)
        is PressTouchBarItem -> CborEncoder.encodeMessage(18) {
            put(0, pid)
            put(1, path.map(Int::toCborInt))
        }
        is FetchLauncher -> CborEncoder.encodeMessage(19) {
            put(0, cachedIcons.map(CborValue::Text))
        }
        is OpenApp -> CborEncoder.encodeMessage(20) { put(0, path) }
        is ShowWindow -> CborEncoder.encodeMessage(21) {
            put(0, id)
            put(1, pid)
        }
        is CloseWindow -> CborEncoder.encodeMessage(22) {
            put(0, id)
            put(1, pid)
        }
        is Unlock -> CborEncoder.encodeMessage(23) { put(0, password) }
        is SetAudio -> CborEncoder.encodeMessage(24) { put(0, on) }
        is CaptureFailed -> CborEncoder.encodeMessage(25) { put(0, reason.toCbor()) }
        is FetchDockMenu -> CborEncoder.encodeMessage(26) { put(0, path) }
        is PressDockMenuItem -> CborEncoder.encodeMessage(27) {
            put(0, path)
            put(1, item.map(Int::toCborInt))
        }
        is SetTouchBarValue -> CborEncoder.encodeMessage(28) {
            put(0, pid)
            put(1, path.map(Int::toCborInt))
            put(2, value)
        }
        SubscribeWindowSettled -> CborEncoder.encodeMessage(29)
        SubscribeClipboard -> CborEncoder.encodeMessage(30)
        FetchClipboard -> CborEncoder.encodeMessage(31)
        is SetClipboard -> CborEncoder.encodeMessage(32) { put(0, text) }
        is SetMaxFPS -> CborEncoder.encodeMessage(33) { put(0, fps) }
        is SetScale -> CborEncoder.encodeMessage(34) { put(0, scale) }
        SubscribeClipboardImage -> CborEncoder.encodeMessage(35)
        FetchClipboardImage -> CborEncoder.encodeMessage(36)
        is SetClipboardImage -> CborEncoder.encodeMessage(37) { put(0, image.toCbor()) }
        is FileTransferStart -> CborEncoder.encodeMessage(38) { put(0, file.toCbor()) }
        is FileTransferFinish -> CborEncoder.encodeMessage(39) {
            put(0, id)
            putIfPresent(1, sha256)
        }
        is FileTransferCancel -> CborEncoder.encodeMessage(40) { put(0, id) }
        FetchHostFiles -> CborEncoder.encodeMessage(41)
        is RequestHostFile -> CborEncoder.encodeMessage(42) { put(0, id) }
        SubscribeHostFiles -> CborEncoder.encodeMessage(43)
        FetchHostFeatures -> CborEncoder.encodeMessage(44)
        SubscribeAuthPrompts -> CborEncoder.encodeMessage(45)
        is AuthPromptRespond -> CborEncoder.encodeMessage(46) {
            put(0, id)
            put(1, approved)
            putIfPresent(2, password)
        }
        is RestartManagedService -> CborEncoder.encodeMessage(47) { put(0, service.toCbor()) }
        SubscribeCursorShape -> CborEncoder.encodeMessage(48)
        is SetDesktopMode -> CborEncoder.encodeMessage(49) {
            put(0, mode.toCbor())
            putIfPresent(1, display?.toCbor())
        }
        is SetAudioConfig -> CborEncoder.encodeMessage(52) {
            put(0, profile.toCbor())
            putIfPresent(1, bitrate)
            putIfPresent(2, deliveryMode?.toCbor())
            putIfPresent(3, muteHostAudio)
        }
    }

    companion object {
        private val ADMISSION_ONLY = setOf(RelayPhase.ADMISSION)
        private val ADMISSION_OR_ADMITTED = setOf(RelayPhase.ADMISSION, RelayPhase.ADMITTED)
        private val ADMITTED_ONLY = setOf(RelayPhase.ADMITTED)
        private val ADMITTED_OR_SESSION = setOf(RelayPhase.ADMITTED, RelayPhase.SESSION)
        private val SESSION_ONLY = setOf(RelayPhase.SESSION)

        fun decode(payload: ByteArray): ControlRequest = try {
            CborDecoder.decodeMessage(payload) { caseKey, m ->
                when (caseKey) {
                    0 -> RequestCode(client = m.requireObject(0, ClientInfo::fromCbor))
                    1 -> PasskeyCommit(round = m.requireInt(0), commitment = m.requireBytes(1))
                    2 -> PasskeyReveal(round = m.requireInt(0), nonce = m.requireBytes(1))
                    3 -> Authenticate(
                        password = m.requireString(0),
                        client = m.requireObject(1, ClientInfo::fromCbor),
                    )
                    4 -> RequestPairing
                    5 -> FetchPreview
                    6 -> BeginSession(
                        options = m.requireObject(0, SessionOptions::fromCbor),
                        role = m.requireObject(1, SessionRole::fromCbor),
                    )
                    7 -> TakeControl
                    8 -> ResizeDisplay(display = m.requireObject(0, DisplaySize::fromCbor))
                    9 -> RequestKeyframe
                    10 -> SetMaxBitrate(bitrate = m.requireInt(0))
                    11 -> SetFitsContent(fits = m.requireBoolean(0))
                    12 -> Text(text = m.requireString(0))
                    13 -> LeaveTextInput
                    14 -> FetchMenuBar
                    15 -> FetchMenu(pid = m.requireInt(0), index = m.requireInt(1))
                    16 -> PressMenuItem(pid = m.requireInt(0), path = m.requireList(1, CborValue::asInt))
                    17 -> FetchTouchBar
                    18 -> PressTouchBarItem(pid = m.requireInt(0), path = m.requireList(1, CborValue::asInt))
                    19 -> FetchLauncher(cachedIcons = m.requireList(0, CborValue::asString))
                    20 -> OpenApp(path = m.requireString(0))
                    21 -> ShowWindow(id = m.requireUInt(0), pid = m.requireInt(1))
                    22 -> CloseWindow(id = m.requireUInt(0), pid = m.requireInt(1))
                    23 -> Unlock(password = m.requireString(0))
                    24 -> SetAudio(on = m.requireBoolean(0))
                    25 -> CaptureFailed(reason = m.requireObject(0, CaptureFailure::fromCbor))
                    26 -> FetchDockMenu(path = m.requireString(0))
                    27 -> PressDockMenuItem(
                        path = m.requireString(0),
                        item = m.requireList(1, CborValue::asInt),
                    )
                    28 -> SetTouchBarValue(
                        pid = m.requireInt(0),
                        path = m.requireList(1, CborValue::asInt),
                        value = m.requireDouble(2),
                    )
                    29 -> SubscribeWindowSettled
                    30 -> SubscribeClipboard
                    31 -> FetchClipboard
                    32 -> SetClipboard(text = m.requireString(0))
                    33 -> SetMaxFPS(fps = m.requireInt(0))
                    34 -> SetScale(scale = m.requireDouble(0))
                    35 -> SubscribeClipboardImage
                    36 -> FetchClipboardImage
                    37 -> SetClipboardImage(image = m.requireObject(0, ClipboardImageInfo::fromCbor))
                    38 -> FileTransferStart(file = m.requireObject(0, FileTransferInfo::fromCbor))
                    39 -> FileTransferFinish(id = m.requireString(0), sha256 = m.optionalString(1))
                    40 -> FileTransferCancel(id = m.requireString(0))
                    41 -> FetchHostFiles
                    42 -> RequestHostFile(id = m.requireString(0))
                    43 -> SubscribeHostFiles
                    44 -> FetchHostFeatures
                    45 -> SubscribeAuthPrompts
                    46 -> AuthPromptRespond(
                        id = m.requireString(0),
                        approved = m.requireBoolean(1),
                        password = m.optionalString(2),
                    )
                    47 -> RestartManagedService(service = m.requireObject(0, ManagedServiceKind::fromCbor))
                    48 -> SubscribeCursorShape
                    49 -> SetDesktopMode(
                        mode = m.requireObject(0, DesktopMode::fromCbor),
                        display = m.optionalObject(1, DisplaySize::fromCbor),
                    )
                    52 -> SetAudioConfig(
                        profile = m.requireObject(0, AudioProfile::fromCbor),
                        bitrate = m.optionalInt(1),
                        deliveryMode = m.optionalObject(2, AudioDeliveryMode::fromCbor),
                        muteHostAudio = m.optionalBoolean(3),
                    )
                    else -> throw CborException("unknown ControlRequest case: $caseKey")
                }
            }
        } catch (e: CborException) {
            throw WireException(RelayChannel.CONTROL, e.message ?: "malformed control request", e)
        }
    }
}
