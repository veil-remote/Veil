package com.veil.protocol

/**
 * Host -> client control messages on [RelayChannel.CONTROL] (`Protocol/v1.md` §5.2).
 * Cases 50 and 51 are intentionally reserved and rejected on decode.
 */
sealed interface ControlResponse {
    data class Hello(val host: HostInfo) : ControlResponse
    data object PairingRequired : ControlResponse
    data class PasswordRequired(val user: MacUser) : ControlResponse
    data object PasswordRejected : ControlResponse
    data object EnterCode : ControlResponse

    data class PasskeyCommit(val round: Int, val commitment: ByteArray) : ControlResponse {
        override fun equals(other: Any?): Boolean =
            this === other || (other is PasskeyCommit && round == other.round && commitment.contentEquals(other.commitment))

        override fun hashCode(): Int = 31 * round + commitment.contentHashCode()
    }

    data class PasskeyReveal(val round: Int, val nonce: ByteArray) : ControlResponse {
        override fun equals(other: Any?): Boolean =
            this === other || (other is PasskeyReveal && round == other.round && nonce.contentEquals(other.nonce))

        override fun hashCode(): Int = 31 * round + nonce.contentHashCode()
    }

    data class CodeRejected(val reason: CodeRejection) : ControlResponse
    data class AuthenticationFailed(val reason: AuthenticationFailure) : ControlResponse
    data class SessionReady(
        val display: DisplaySize,
        val videoCodec: VideoCodec,
        val audioCodec: AudioCodec,
    ) : ControlResponse

    data class ControllerChanged(val controller: Controller, val showsWindow: Boolean) : ControlResponse
    data class SessionFailed(val message: String) : ControlResponse
    data class Display(val display: DisplaySize) : ControlResponse
    data class Quality(val quality: StreamQuality) : ControlResponse
    data class MenuBarState(val menuBar: MenuBar) : ControlResponse
    data class Menu(val pid: Int, val index: Int, val items: List<MenuItem>) : ControlResponse
    data class MenuFailed(val message: String) : ControlResponse
    data class Launcher(val contents: LauncherContents) : ControlResponse
    data object Launched : ControlResponse
    data class LaunchFailed(val message: String) : ControlResponse
    data class AwaitingWindow(val appName: String) : ControlResponse
    data object NoWindowOpened : ControlResponse
    data object WindowClosed : ControlResponse
    data class CloseFailed(val message: String) : ControlResponse
    data class TouchBar(val pid: Int, val items: List<TouchBarItem>) : ControlResponse
    data class TouchBarFailed(val message: String) : ControlResponse
    data class TextInputFocus(val state: TextInputState?) : ControlResponse
    data class TextInputMoved(val state: TextInputState) : ControlResponse
    data class ScreenLocked(val user: MacUser) : ControlResponse
    data object ScreenUnlocked : ControlResponse
    data class UnlockFailed(val reason: UnlockFailure) : ControlResponse
    data class CaptureWanted(val camera: CameraWant?) : ControlResponse
    data object RequestCameraKeyframe : ControlResponse
    data class DockMenu(val path: String, val items: List<MenuItem>) : ControlResponse
    data class WindowSettled(val id: UInt, val width: UInt, val height: UInt) : ControlResponse
    data class Clipboard(val text: String?) : ControlResponse
    data class ClipboardImage(val image: ClipboardImageInfo?) : ControlResponse
    data class FileTransferAck(val id: String, val accepted: Boolean, val reason: String?) : ControlResponse
    data class FileTransferProgress(val id: String, val bytesTransferred: ULong) : ControlResponse
    data class FileTransferCompleted(val id: String, val savedPath: String?, val sha256: String?) : ControlResponse
    data class FileTransferFailed(val id: String, val reason: String) : ControlResponse
    data class HostFiles(val files: List<FileTransferInfo>) : ControlResponse
    data class FileTransferStart(val file: FileTransferInfo) : ControlResponse
    data class HostFeatures(val features: List<HostFeature>) : ControlResponse
    data class AuthPromptDetected(val prompt: AuthPromptInfo) : ControlResponse
    data class AuthPromptDismissed(val id: String) : ControlResponse
    data class AuthPromptResult(val id: String, val ok: Boolean, val reason: String?) : ControlResponse
    data class ManagedServiceRestarted(
        val service: ManagedServiceKind,
        val ok: Boolean,
        val message: String?,
    ) : ControlResponse

    data class CursorShapeChanged(val shape: CursorShape) : ControlResponse
    data class DesktopModeChanged(val mode: DesktopMode, val display: DisplaySize) : ControlResponse
    data class AudioConfigApplied(val config: AudioStreamConfig) : ControlResponse

    fun encode(): ByteArray = when (this) {
        is Hello -> CborEncoder.encodeMessage(0) { put(0, host.toCbor()) }
        PairingRequired -> CborEncoder.encodeMessage(1)
        is PasswordRequired -> CborEncoder.encodeMessage(2) { put(0, user.toCbor()) }
        PasswordRejected -> CborEncoder.encodeMessage(3)
        EnterCode -> CborEncoder.encodeMessage(4)
        is PasskeyCommit -> CborEncoder.encodeMessage(5) {
            put(0, round)
            put(1, commitment)
        }
        is PasskeyReveal -> CborEncoder.encodeMessage(6) {
            put(0, round)
            put(1, nonce)
        }
        is CodeRejected -> CborEncoder.encodeMessage(7) { put(0, reason.toCbor()) }
        is AuthenticationFailed -> CborEncoder.encodeMessage(8) { put(0, reason.toCbor()) }
        is SessionReady -> CborEncoder.encodeMessage(9) {
            put(0, display.toCbor())
            put(1, videoCodec.toCbor())
            put(2, audioCodec.toCbor())
        }
        is ControllerChanged -> CborEncoder.encodeMessage(10) {
            put(0, controller.toCbor())
            put(1, showsWindow)
        }
        is SessionFailed -> CborEncoder.encodeMessage(11) { put(0, message) }
        is Display -> CborEncoder.encodeMessage(12) { put(0, display.toCbor()) }
        is Quality -> CborEncoder.encodeMessage(13) { put(0, quality.toCbor()) }
        is MenuBarState -> CborEncoder.encodeMessage(14) { put(0, menuBar.toCbor()) }
        is Menu -> CborEncoder.encodeMessage(15) {
            put(0, pid)
            put(1, index)
            put(2, items.map(MenuItem::toCbor))
        }
        is MenuFailed -> CborEncoder.encodeMessage(16) { put(0, message) }
        is Launcher -> CborEncoder.encodeMessage(17) { put(0, contents.toCbor()) }
        Launched -> CborEncoder.encodeMessage(18)
        is LaunchFailed -> CborEncoder.encodeMessage(19) { put(0, message) }
        is AwaitingWindow -> CborEncoder.encodeMessage(20) { put(0, appName) }
        NoWindowOpened -> CborEncoder.encodeMessage(21)
        WindowClosed -> CborEncoder.encodeMessage(22)
        is CloseFailed -> CborEncoder.encodeMessage(23) { put(0, message) }
        is TouchBar -> CborEncoder.encodeMessage(24) {
            put(0, pid)
            put(1, items.map(TouchBarItem::toCbor))
        }
        is TouchBarFailed -> CborEncoder.encodeMessage(25) { put(0, message) }
        is TextInputFocus -> CborEncoder.encodeMessage(26) { putIfPresent(0, state?.toCbor()) }
        is TextInputMoved -> CborEncoder.encodeMessage(27) { put(0, state.toCbor()) }
        is ScreenLocked -> CborEncoder.encodeMessage(28) { put(0, user.toCbor()) }
        ScreenUnlocked -> CborEncoder.encodeMessage(29)
        is UnlockFailed -> CborEncoder.encodeMessage(30) { put(0, reason.toCbor()) }
        is CaptureWanted -> CborEncoder.encodeMessage(31) { putIfPresent(0, camera?.toCbor()) }
        RequestCameraKeyframe -> CborEncoder.encodeMessage(32)
        is DockMenu -> CborEncoder.encodeMessage(33) {
            put(0, path)
            put(1, items.map(MenuItem::toCbor))
        }
        is WindowSettled -> CborEncoder.encodeMessage(34) {
            put(0, id)
            put(1, width)
            put(2, height)
        }
        is Clipboard -> CborEncoder.encodeMessage(35) { putIfPresent(0, text) }
        is ClipboardImage -> CborEncoder.encodeMessage(36) { putIfPresent(0, image?.toCbor()) }
        is FileTransferAck -> CborEncoder.encodeMessage(37) {
            put(0, id)
            put(1, accepted)
            putIfPresent(2, reason)
        }
        is FileTransferProgress -> CborEncoder.encodeMessage(38) {
            put(0, id)
            put(1, bytesTransferred)
        }
        is FileTransferCompleted -> CborEncoder.encodeMessage(39) {
            put(0, id)
            putIfPresent(1, savedPath)
            putIfPresent(2, sha256)
        }
        is FileTransferFailed -> CborEncoder.encodeMessage(40) {
            put(0, id)
            put(1, reason)
        }
        is HostFiles -> CborEncoder.encodeMessage(41) {
            put(0, files.map(FileTransferInfo::toCbor))
        }
        is FileTransferStart -> CborEncoder.encodeMessage(42) { put(0, file.toCbor()) }
        is HostFeatures -> CborEncoder.encodeMessage(43) {
            put(0, features.map(HostFeature::toCbor))
        }
        is AuthPromptDetected -> CborEncoder.encodeMessage(44) { put(0, prompt.toCbor()) }
        is AuthPromptDismissed -> CborEncoder.encodeMessage(45) { put(0, id) }
        is AuthPromptResult -> CborEncoder.encodeMessage(46) {
            put(0, id)
            put(1, ok)
            putIfPresent(2, reason)
        }
        is ManagedServiceRestarted -> CborEncoder.encodeMessage(47) {
            put(0, service.toCbor())
            put(1, ok)
            putIfPresent(2, message)
        }
        is CursorShapeChanged -> CborEncoder.encodeMessage(48) { put(0, shape.toCbor()) }
        is DesktopModeChanged -> CborEncoder.encodeMessage(49) {
            put(0, mode.toCbor())
            put(1, display.toCbor())
        }
        is AudioConfigApplied -> CborEncoder.encodeMessage(52) { put(0, config.toCbor()) }
    }

    companion object {
        fun decode(payload: ByteArray): ControlResponse = try {
            CborDecoder.decodeMessage(payload) { caseKey, m ->
                when (caseKey) {
                    0 -> Hello(host = m.requireObject(0, HostInfo::fromCbor))
                    1 -> PairingRequired
                    2 -> PasswordRequired(user = m.requireObject(0, MacUser::fromCbor))
                    3 -> PasswordRejected
                    4 -> EnterCode
                    5 -> PasskeyCommit(round = m.requireInt(0), commitment = m.requireBytes(1))
                    6 -> PasskeyReveal(round = m.requireInt(0), nonce = m.requireBytes(1))
                    7 -> CodeRejected(reason = m.requireObject(0, CodeRejection::fromCbor))
                    8 -> AuthenticationFailed(reason = m.requireObject(0, AuthenticationFailure::fromCbor))
                    9 -> SessionReady(
                        display = m.requireObject(0, DisplaySize::fromCbor),
                        videoCodec = m.requireObject(1, VideoCodec::fromCbor),
                        audioCodec = m.requireObject(2, AudioCodec::fromCbor),
                    )
                    10 -> ControllerChanged(
                        controller = m.requireObject(0, Controller::fromCbor),
                        showsWindow = m.requireBoolean(1),
                    )
                    11 -> SessionFailed(message = m.requireString(0))
                    12 -> Display(display = m.requireObject(0, DisplaySize::fromCbor))
                    13 -> Quality(quality = m.requireObject(0, StreamQuality::fromCbor))
                    14 -> MenuBarState(menuBar = m.requireObject(0, MenuBar::fromCbor))
                    15 -> Menu(
                        pid = m.requireInt(0),
                        index = m.requireInt(1),
                        items = m.requireList(2, MenuItem::fromCbor),
                    )
                    16 -> MenuFailed(message = m.requireString(0))
                    17 -> Launcher(contents = m.requireObject(0, LauncherContents::fromCbor))
                    18 -> Launched
                    19 -> LaunchFailed(message = m.requireString(0))
                    20 -> AwaitingWindow(appName = m.requireString(0))
                    21 -> NoWindowOpened
                    22 -> WindowClosed
                    23 -> CloseFailed(message = m.requireString(0))
                    24 -> TouchBar(
                        pid = m.requireInt(0),
                        items = m.requireList(1, TouchBarItem::fromCbor),
                    )
                    25 -> TouchBarFailed(message = m.requireString(0))
                    26 -> TextInputFocus(state = m.optionalObject(0, TextInputState::fromCbor))
                    27 -> TextInputMoved(state = m.requireObject(0, TextInputState::fromCbor))
                    28 -> ScreenLocked(user = m.requireObject(0, MacUser::fromCbor))
                    29 -> ScreenUnlocked
                    30 -> UnlockFailed(reason = m.requireObject(0, UnlockFailure::fromCbor))
                    31 -> CaptureWanted(camera = m.optionalObject(0, CameraWant::fromCbor))
                    32 -> RequestCameraKeyframe
                    33 -> DockMenu(
                        path = m.requireString(0),
                        items = m.requireList(1, MenuItem::fromCbor),
                    )
                    34 -> WindowSettled(
                        id = m.requireUInt(0),
                        width = m.requireUInt(1),
                        height = m.requireUInt(2),
                    )
                    35 -> Clipboard(text = m.optionalString(0))
                    36 -> ClipboardImage(image = m.optionalObject(0, ClipboardImageInfo::fromCbor))
                    37 -> FileTransferAck(
                        id = m.requireString(0),
                        accepted = m.requireBoolean(1),
                        reason = m.optionalString(2),
                    )
                    38 -> FileTransferProgress(
                        id = m.requireString(0),
                        bytesTransferred = m.requireULong(1),
                    )
                    39 -> FileTransferCompleted(
                        id = m.requireString(0),
                        savedPath = m.optionalString(1),
                        sha256 = m.optionalString(2),
                    )
                    40 -> FileTransferFailed(
                        id = m.requireString(0),
                        reason = m.requireString(1),
                    )
                    41 -> HostFiles(files = m.requireList(0, FileTransferInfo::fromCbor))
                    42 -> FileTransferStart(file = m.requireObject(0, FileTransferInfo::fromCbor))
                    43 -> HostFeatures(features = m.requireList(0, HostFeature::fromCbor))
                    44 -> AuthPromptDetected(prompt = m.requireObject(0, AuthPromptInfo::fromCbor))
                    45 -> AuthPromptDismissed(id = m.requireString(0))
                    46 -> AuthPromptResult(
                        id = m.requireString(0),
                        ok = m.requireBoolean(1),
                        reason = m.optionalString(2),
                    )
                    47 -> ManagedServiceRestarted(
                        service = m.requireObject(0, ManagedServiceKind::fromCbor),
                        ok = m.requireBoolean(1),
                        message = m.optionalString(2),
                    )
                    48 -> CursorShapeChanged(shape = m.requireObject(0, CursorShape::fromCbor))
                    49 -> DesktopModeChanged(
                        mode = m.requireObject(0, DesktopMode::fromCbor),
                        display = m.requireObject(1, DisplaySize::fromCbor),
                    )
                    52 -> AudioConfigApplied(config = m.requireObject(0, AudioStreamConfig::fromCbor))
                    else -> throw CborException("unknown ControlResponse case: $caseKey")
                }
            }
        } catch (e: CborException) {
            throw WireException(RelayChannel.CONTROL, e.message ?: "malformed control response", e)
        }
    }
}
