package com.veil.protocol

/** Device category reported during pairing, authentication, and discovery (`Protocol/v1.md` §5.3). */
enum class DeviceKind(val rawValue: Int, val tag: String) {
    IPHONE(0, "iphone"),
    IPAD(1, "ipad"),
    DUO(2, "duo"),
    ANDROID(3, "android"),
    HARMONY(4, "harmony"),
    MAC(5, "mac"),
    PC(6, "pc");

    fun toCbor(): CborValue = CborValue.Unsigned(rawValue.toULong())

    companion object {
        fun fromRawValue(value: Int): DeviceKind =
            entries.firstOrNull { it.rawValue == value }
                ?: throw CborException("unknown DeviceKind: $value")

        fun fromTag(tag: String): DeviceKind? = entries.firstOrNull { it.tag == tag }

        fun fromCbor(value: CborValue): DeviceKind = fromRawValue(value.asInt())
    }
}

enum class HostPlatform(val rawValue: Int) {
    MACOS(0),
    WINDOWS(1),
    LINUX(2);

    val deviceKind: DeviceKind
        get() = if (this == MACOS) DeviceKind.MAC else DeviceKind.PC

    fun toCbor(): CborValue = CborValue.Unsigned(rawValue.toULong())

    companion object {
        fun fromRawValue(value: Int): HostPlatform =
            entries.firstOrNull { it.rawValue == value }
                ?: throw CborException("unknown HostPlatform: $value")

        fun fromCbor(value: CborValue): HostPlatform = fromRawValue(value.asInt())
    }
}

enum class HostFeature(val rawValue: Int, val extensionBottleToken: String? = null) {
    LAUNCHER(0),
    MENU_BAR(1),
    TOUCH_BAR(2),
    TEXT_INPUT(3),
    UNLOCK(4),
    AUDIO(5),
    CAMERA(6),
    DYNAMIC_STREAM_CONTROL(7, "dynamicStreamControl"),
    RICH_CLIPBOARD(8, "richClipboard"),
    FILE_TRANSFER(9, "fileTransfer"),
    WINDOW_SETTLED(10, "windowSettled"),
    CLIPBOARD(11, "clipboard"),
    STYLUS_PRESSURE(12, "stylusPressure"),
    AUTH_APPROVAL(13, "authApproval"),
    PROCESS_RECOVERY(14, "processRecovery"),
    CURSOR_SHAPE(15, "cursorShape"),
    FULL_DESKTOP(16, "fullDesktop"),
    HIGH_FIDELITY_AUDIO(17, "highFidelityAudio");

    fun toCbor(): CborValue = CborValue.Unsigned(rawValue.toULong())

    companion object {
        /** Baseline v0.1.4 features safe inside `ControlResponse.Hello`. */
        val baselineV1: List<HostFeature> = listOf(
            LAUNCHER,
            MENU_BAR,
            TOUCH_BAR,
            TEXT_INPUT,
            UNLOCK,
            AUDIO,
            CAMERA,
        )

        fun fromRawValue(value: Int): HostFeature =
            entries.firstOrNull { it.rawValue == value }
                ?: throw CborException("unknown HostFeature: $value")

        fun fromExtensionBottleToken(token: String): HostFeature? =
            entries.firstOrNull { it.extensionBottleToken == token }

        fun fromCbor(value: CborValue): HostFeature = fromRawValue(value.asInt())
    }
}

enum class SessionRole(val rawValue: Int) {
    CONTROL(0),
    OBSERVE(1);

    fun toCbor(): CborValue = CborValue.Unsigned(rawValue.toULong())

    companion object {
        fun fromRawValue(value: Int): SessionRole =
            entries.firstOrNull { it.rawValue == value }
                ?: throw CborException("unknown SessionRole: $value")

        fun fromCbor(value: CborValue): SessionRole = fromRawValue(value.asInt())
    }
}

enum class VideoCodec(val rawValue: Int) {
    HEVC(0),
    H264(1);

    fun toCbor(): CborValue = CborValue.Unsigned(rawValue.toULong())

    companion object {
        fun fromRawValue(value: Int): VideoCodec =
            entries.firstOrNull { it.rawValue == value }
                ?: throw CborException("unknown VideoCodec: $value")

        fun fromCbor(value: CborValue): VideoCodec = fromRawValue(value.asInt())
    }
}

enum class AudioCodec(val rawValue: Int) {
    AAC_ELD(0),
    OPUS(1);

    fun toCbor(): CborValue = CborValue.Unsigned(rawValue.toULong())

    companion object {
        fun fromRawValue(value: Int): AudioCodec =
            entries.firstOrNull { it.rawValue == value }
                ?: throw CborException("unknown AudioCodec: $value")

        fun fromCbor(value: CborValue): AudioCodec = fromRawValue(value.asInt())
    }
}

enum class CaptureFailure(val rawValue: Int) {
    DENIED(0),
    BACKGROUND(1),
    BUSY(2),
    THERMAL(3),
    OFF(4);

    fun toCbor(): CborValue = CborValue.Unsigned(rawValue.toULong())

    companion object {
        fun fromRawValue(value: Int): CaptureFailure =
            entries.firstOrNull { it.rawValue == value }
                ?: throw CborException("unknown CaptureFailure: $value")

        fun fromCbor(value: CborValue): CaptureFailure = fromRawValue(value.asInt())
    }
}

enum class AuthenticationFailure(val rawValue: Int) {
    WRONG_PASSWORD(0),
    DENIED(1),
    TOO_MANY_ATTEMPTS(2),
    PAIRING_CLOSED(3);

    fun toCbor(): CborValue = CborValue.Unsigned(rawValue.toULong())

    companion object {
        fun fromRawValue(value: Int): AuthenticationFailure =
            entries.firstOrNull { it.rawValue == value }
                ?: throw CborException("unknown AuthenticationFailure: $value")

        fun fromCbor(value: CborValue): AuthenticationFailure = fromRawValue(value.asInt())
    }
}

enum class CodeRejection(val rawValue: Int) {
    WRONG(0),
    TOO_SOON(1);

    fun toCbor(): CborValue = CborValue.Unsigned(rawValue.toULong())

    companion object {
        fun fromRawValue(value: Int): CodeRejection =
            entries.firstOrNull { it.rawValue == value }
                ?: throw CborException("unknown CodeRejection: $value")

        fun fromCbor(value: CborValue): CodeRejection = fromRawValue(value.asInt())
    }
}

enum class UnlockFailure(val rawValue: Int) {
    WRONG_PASSWORD(0),
    TOO_MANY_ATTEMPTS(1);

    fun toCbor(): CborValue = CborValue.Unsigned(rawValue.toULong())

    companion object {
        fun fromRawValue(value: Int): UnlockFailure =
            entries.firstOrNull { it.rawValue == value }
                ?: throw CborException("unknown UnlockFailure: $value")

        fun fromCbor(value: CborValue): UnlockFailure = fromRawValue(value.asInt())
    }
}

enum class AuthPromptKind(val rawValue: Int) {
    TOUCH_ID(0),
    PASSWORD(1),
    SAFARI_PASSWORDS(2),
    SUDO(3);

    fun toCbor(): CborValue = CborValue.Unsigned(rawValue.toULong())

    companion object {
        fun fromRawValue(value: Int): AuthPromptKind =
            entries.firstOrNull { it.rawValue == value }
                ?: throw CborException("unknown AuthPromptKind: $value")

        fun fromCbor(value: CborValue): AuthPromptKind = fromRawValue(value.asInt())
    }
}

enum class ManagedServiceKind(val rawValue: Int) {
    ORCA(0),
    PINNACE_HOST_SELF(1);

    fun toCbor(): CborValue = CborValue.Unsigned(rawValue.toULong())

    companion object {
        fun fromRawValue(value: Int): ManagedServiceKind =
            entries.firstOrNull { it.rawValue == value }
                ?: throw CborException("unknown ManagedServiceKind: $value")

        fun fromCbor(value: CborValue): ManagedServiceKind = fromRawValue(value.asInt())
    }
}

enum class CursorShape(val rawValue: Int) {
    ARROW(0),
    I_BEAM(1),
    POINTING_HAND(2),
    OPEN_HAND(3),
    CLOSED_HAND(4),
    CROSSHAIR(5),
    RESIZE_LEFT_RIGHT(6),
    RESIZE_UP_DOWN(7);

    fun toCbor(): CborValue = CborValue.Unsigned(rawValue.toULong())

    companion object {
        fun fromRawValue(value: Int): CursorShape =
            entries.firstOrNull { it.rawValue == value }
                ?: throw CborException("unknown CursorShape: $value")

        fun fromCbor(value: CborValue): CursorShape = fromRawValue(value.asInt())
    }
}

enum class DesktopMode(val rawValue: Int) {
    SINGLE_APP(0),
    FULL_DESKTOP(1);

    fun toCbor(): CborValue = CborValue.Unsigned(rawValue.toULong())

    companion object {
        fun fromRawValue(value: Int): DesktopMode =
            entries.firstOrNull { it.rawValue == value }
                ?: throw CborException("unknown DesktopMode: $value")

        fun fromCbor(value: CborValue): DesktopMode = fromRawValue(value.asInt())
    }
}

enum class AudioProfile(val rawValue: Int) {
    LEGACY_AAC_ELD(0),
    PCM_LOSSLESS(1),
    OPUS_HIGH(2),
    OPUS_STANDARD(3),
    AUTO(4);

    fun toCbor(): CborValue = CborValue.Unsigned(rawValue.toULong())

    companion object {
        fun fromRawValue(value: Int): AudioProfile =
            entries.firstOrNull { it.rawValue == value }
                ?: throw CborException("unknown AudioProfile: $value")

        fun fromCbor(value: CborValue): AudioProfile = fromRawValue(value.asInt())
    }
}

enum class AudioWireCodec(val rawValue: Int) {
    AAC_ELD(0),
    PCM_INT16_LE(1),
    OPUS(2);

    fun toCbor(): CborValue = CborValue.Unsigned(rawValue.toULong())

    companion object {
        fun fromRawValue(value: Int): AudioWireCodec =
            entries.firstOrNull { it.rawValue == value }
                ?: throw CborException("unknown AudioWireCodec: $value")

        fun fromCbor(value: CborValue): AudioWireCodec = fromRawValue(value.asInt())
    }
}

enum class AudioDeliveryMode(val rawValue: Int) {
    LOW_LATENCY(0),
    QUALITY_PRIORITY(1);

    fun toCbor(): CborValue = CborValue.Unsigned(rawValue.toULong())

    companion object {
        fun fromRawValue(value: Int): AudioDeliveryMode =
            entries.firstOrNull { it.rawValue == value }
                ?: throw CborException("unknown AudioDeliveryMode: $value")

        fun fromCbor(value: CborValue): AudioDeliveryMode = fromRawValue(value.asInt())
    }
}

/** The phases of a relay connection, in order (`Protocol/v1.md` §6). */
enum class RelayPhase {
    ADMISSION,
    ADMITTED,
    STARTING,
    SESSION,
}

data class ClientInfo(
    val name: String,
    val kind: DeviceKind = DeviceKind.IPHONE,
) {
    fun toCbor(): CborValue = CborMapBuilder()
        .put(0, name)
        .put(1, kind.toCbor())
        .build()

    companion object {
        fun fromCbor(value: CborValue): ClientInfo = value.decodeMap { m ->
            ClientInfo(
                name = m.requireString(0),
                kind = m.requireObject(1, DeviceKind::fromCbor),
            )
        }
    }
}

data class MacUser(
    val name: String,
    val picture: ByteArray?,
    val computerName: String,
) {
    fun toCbor(): CborValue = CborMapBuilder()
        .put(0, name)
        .putIfPresent(1, picture)
        .put(2, computerName)
        .build()

    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is MacUser) return false
        if (name != other.name || computerName != other.computerName) return false
        return when {
            picture == null && other.picture == null -> true
            picture != null && other.picture != null -> picture.contentEquals(other.picture)
            else -> false
        }
    }

    override fun hashCode(): Int {
        var result = name.hashCode()
        result = 31 * result + (picture?.contentHashCode() ?: 0)
        result = 31 * result + computerName.hashCode()
        return result
    }

    companion object {
        fun fromCbor(value: CborValue): MacUser = value.decodeMap { m ->
            MacUser(
                name = m.requireString(0),
                picture = m.optionalBytes(1),
                computerName = m.requireString(2),
            )
        }
    }
}

data class HostInfo(
    val computerName: String,
    val platform: HostPlatform,
    val features: List<HostFeature>,
    val controller: String?,
    val locked: MacUser?,
) {
    fun toCbor(): CborValue = CborMapBuilder()
        .put(0, computerName)
        .put(1, platform.toCbor())
        .put(2, features.map(HostFeature::toCbor))
        .putIfPresent(3, controller)
        .putIfPresent(4, locked?.toCbor())
        .build()

    companion object {
        fun fromCbor(value: CborValue): HostInfo = value.decodeMap { m ->
            HostInfo(
                computerName = m.requireString(0),
                platform = m.requireObject(1, HostPlatform::fromCbor),
                features = m.requireList(2, HostFeature::fromCbor),
                controller = m.optionalString(3),
                locked = m.optionalObject(4, MacUser::fromCbor),
            )
        }
    }
}

data class DisplaySize(
    val width: Int,
    val height: Int,
) {
    fun toCbor(): CborValue = CborMapBuilder()
        .put(0, width)
        .put(1, height)
        .build()

    companion object {
        fun fromCbor(value: CborValue): DisplaySize = value.decodeMap { m ->
            DisplaySize(
                width = m.requireInt(0),
                height = m.requireInt(1),
            )
        }
    }
}

data class SessionOptions(
    val display: DisplaySize,
    val maxBitrate: Int,
    val fullChroma: Boolean,
    val hdr: Boolean,
    val maxFPS: Int?,
    val fitsContent: Boolean,
    val videoCodecs: List<VideoCodec>,
    val audioCodecs: List<AudioCodec>,
    val audio: Boolean,
) {
    fun toCbor(): CborValue = CborMapBuilder()
        .put(0, display.toCbor())
        .put(1, maxBitrate)
        .put(2, fullChroma)
        .put(3, hdr)
        .putIfPresent(4, maxFPS)
        .put(5, fitsContent)
        .put(6, videoCodecs.map(VideoCodec::toCbor))
        .put(7, audioCodecs.map(AudioCodec::toCbor))
        .put(8, audio)
        .build()

    companion object {
        fun fromCbor(value: CborValue): SessionOptions = value.decodeMap { m ->
            SessionOptions(
                display = m.requireObject(0, DisplaySize::fromCbor),
                maxBitrate = m.requireInt(1),
                fullChroma = m.requireBoolean(2),
                hdr = m.requireBoolean(3),
                maxFPS = m.optionalInt(4),
                fitsContent = m.requireBoolean(5),
                videoCodecs = m.requireList(6, VideoCodec::fromCbor),
                audioCodecs = m.requireList(7, AudioCodec::fromCbor),
                audio = m.requireBoolean(8),
            )
        }
    }
}

data class StreamQuality(
    val bitrate: Int,
    val fps: Int,
    val fullChroma: Boolean,
    val scale: Double,
    val hdr: Boolean,
) {
    fun toCbor(): CborValue = CborMapBuilder()
        .put(0, bitrate)
        .put(1, fps)
        .put(2, fullChroma)
        .put(3, scale)
        .put(4, hdr)
        .build()

    companion object {
        fun fromCbor(value: CborValue): StreamQuality = value.decodeMap { m ->
            StreamQuality(
                bitrate = m.requireInt(0),
                fps = m.requireInt(1),
                fullChroma = m.requireBoolean(2),
                scale = m.requireDouble(3),
                hdr = m.requireBoolean(4),
            )
        }
    }
}

sealed interface Controller {
    data object You : Controller
    data class Other(val name: String) : Controller
    data object Nobody : Controller

    fun toCbor(): CborValue = when (this) {
        You -> encodeTaggedEnum(0)
        is Other -> encodeTaggedEnum(1) { put(0, name) }
        Nobody -> encodeTaggedEnum(2)
    }

    companion object {
        fun fromCbor(value: CborValue): Controller = value.decodeTaggedEnum { caseKey, fields ->
            when (caseKey) {
                0 -> You
                1 -> Other(name = fields.requireString(0))
                2 -> Nobody
                else -> throw CborException("unknown Controller case: $caseKey")
            }
        }
    }
}

data class MenuBar(
    val pid: Int,
    val appName: String?,
    val titles: List<String>,
) {
    fun toCbor(): CborValue = CborMapBuilder()
        .put(0, pid)
        .putIfPresent(1, appName)
        .put(2, titles.map(CborValue::Text))
        .build()

    companion object {
        fun fromCbor(value: CborValue): MenuBar = value.decodeMap { m ->
            MenuBar(
                pid = m.requireInt(0),
                appName = m.optionalString(1),
                titles = m.requireList(2, CborValue::asString),
            )
        }
    }
}

data class MenuItem(
    val title: String,
    val isEnabled: Boolean = true,
    val mark: String? = null,
    val shortcut: String? = null,
    val submenu: List<MenuItem>? = null,
) {
    val isSeparator: Boolean
        get() = title.isEmpty() && !isEnabled && submenu == null

    fun toCbor(): CborValue = CborMapBuilder()
        .put(0, title)
        .put(1, isEnabled)
        .putIfPresent(2, mark)
        .putIfPresent(3, shortcut)
        .putListIfPresent(4, submenu, MenuItem::toCbor)
        .build()

    companion object {
        fun fromCbor(value: CborValue): MenuItem = value.decodeMap { m ->
            MenuItem(
                title = m.requireString(0),
                isEnabled = m.requireBoolean(1),
                mark = m.optionalString(2),
                shortcut = m.optionalString(3),
                submenu = m.optionalList(4, MenuItem::fromCbor),
            )
        }
    }
}

data class LauncherContents(
    val windows: List<LauncherWindow>,
    val dock: List<DockApp>,
    val apps: List<LauncherApp>,
    val notice: String? = null,
) {
    fun toCbor(): CborValue = CborMapBuilder()
        .put(0, windows.map(LauncherWindow::toCbor))
        .put(1, dock.map(DockApp::toCbor))
        .put(2, apps.map(LauncherApp::toCbor))
        .putIfPresent(3, notice)
        .build()

    companion object {
        fun fromCbor(value: CborValue): LauncherContents = value.decodeMap { m ->
            LauncherContents(
                windows = m.requireList(0, LauncherWindow::fromCbor),
                dock = m.requireList(1, DockApp::fromCbor),
                apps = m.requireList(2, LauncherApp::fromCbor),
                notice = m.optionalString(3),
            )
        }
    }
}

data class LauncherWindow(
    val id: UInt,
    val pid: Int,
    val title: String,
    val appName: String,
    val appPath: String?,
    val width: Double,
    val height: Double,
) {
    fun toCbor(): CborValue = CborMapBuilder()
        .put(0, id)
        .put(1, pid)
        .put(2, title)
        .put(3, appName)
        .putIfPresent(4, appPath)
        .put(5, width)
        .put(6, height)
        .build()

    companion object {
        fun fromCbor(value: CborValue): LauncherWindow = value.decodeMap { m ->
            LauncherWindow(
                id = m.requireUInt(0),
                pid = m.requireInt(1),
                title = m.requireString(2),
                appName = m.requireString(3),
                appPath = m.optionalString(4),
                width = m.requireDouble(5),
                height = m.requireDouble(6),
            )
        }
    }
}

data class DockApp(
    val path: String,
    val name: String,
    val isRunning: Boolean,
    val badge: String? = null,
) {
    fun toCbor(): CborValue = CborMapBuilder()
        .put(0, path)
        .put(1, name)
        .put(2, isRunning)
        .putIfPresent(3, badge)
        .build()

    companion object {
        fun fromCbor(value: CborValue): DockApp = value.decodeMap { m ->
            DockApp(
                path = m.requireString(0),
                name = m.requireString(1),
                isRunning = m.requireBoolean(2),
                badge = m.optionalString(3),
            )
        }
    }
}

data class LauncherApp(
    val path: String,
    val name: String,
    val fileName: String,
) {
    fun toCbor(): CborValue = CborMapBuilder()
        .put(0, path)
        .put(1, name)
        .put(2, fileName)
        .build()

    companion object {
        fun fromCbor(value: CborValue): LauncherApp = value.decodeMap { m ->
            LauncherApp(
                path = m.requireString(0),
                name = m.requireString(1),
                fileName = m.requireString(2),
            )
        }
    }
}

sealed interface TouchBarItem {
    val id: List<Int>

    data class Buttons(val items: List<TouchBarButton>) : TouchBarItem {
        override val id: List<Int> get() = items.first().path
    }

    data class Scrubber(override val id: List<Int>, val items: List<TouchBarButton>) : TouchBarItem

    data class Slider(val item: TouchBarSlider) : TouchBarItem {
        override val id: List<Int> get() = item.path
    }

    fun toCbor(): CborValue = when (this) {
        is Buttons -> encodeTaggedEnum(0) { put(0, items.map(TouchBarButton::toCbor)) }
        is Scrubber -> encodeTaggedEnum(1) {
            put(0, id.map(Int::toCborInt))
            put(1, items.map(TouchBarButton::toCbor))
        }
        is Slider -> encodeTaggedEnum(2) { put(0, item.toCbor()) }
    }

    companion object {
        fun fromCbor(value: CborValue): TouchBarItem = value.decodeTaggedEnum { caseKey, fields ->
            when (caseKey) {
                0 -> Buttons(items = fields.requireList(0, TouchBarButton::fromCbor))
                1 -> Scrubber(
                    id = fields.requireList(0, CborValue::asInt),
                    items = fields.requireList(1, TouchBarButton::fromCbor),
                )
                2 -> Slider(item = fields.requireObject(0, TouchBarSlider::fromCbor))
                else -> throw CborException("unknown TouchBarItem case: $caseKey")
            }
        }
    }
}

data class TouchBarButton(
    val path: List<Int>,
    val title: String? = null,
    val symbol: String? = null,
    val color: UInt? = null,
    val isEnabled: Boolean = true,
    val isSelected: Boolean = false,
) {
    fun toCbor(): CborValue = CborMapBuilder()
        .put(0, path.map(Int::toCborInt))
        .putIfPresent(1, title)
        .putIfPresent(2, symbol)
        .putIfPresent(3, color)
        .put(4, isEnabled)
        .put(5, isSelected)
        .build()

    companion object {
        fun fromCbor(value: CborValue): TouchBarButton = value.decodeMap { m ->
            TouchBarButton(
                path = m.requireList(0, CborValue::asInt),
                title = m.optionalString(1),
                symbol = m.optionalString(2),
                color = m.optionalUInt(3),
                isEnabled = m.requireBoolean(4),
                isSelected = m.requireBoolean(5),
            )
        }
    }
}

data class TouchBarSlider(
    val path: List<Int>,
    val title: String? = null,
    val symbol: String? = null,
    val value: Double,
    val color: UInt? = null,
    val isEnabled: Boolean = true,
) {
    fun toCbor(): CborValue = CborMapBuilder()
        .put(0, path.map(Int::toCborInt))
        .putIfPresent(1, title)
        .putIfPresent(2, symbol)
        .put(3, value)
        .putIfPresent(4, color)
        .put(5, isEnabled)
        .build()

    companion object {
        fun fromCbor(value: CborValue): TouchBarSlider = value.decodeMap { m ->
            TouchBarSlider(
                path = m.requireList(0, CborValue::asInt),
                title = m.optionalString(1),
                symbol = m.optionalString(2),
                value = m.requireDouble(3),
                color = m.optionalUInt(4),
                isEnabled = m.requireBoolean(5),
            )
        }
    }
}

data class WireRect(
    val x: Double,
    val y: Double,
    val width: Double,
    val height: Double,
) {
    fun toCbor(): CborValue = CborMapBuilder()
        .put(0, x)
        .put(1, y)
        .put(2, width)
        .put(3, height)
        .build()

    companion object {
        fun fromCbor(value: CborValue): WireRect = value.decodeMap { m ->
            WireRect(
                x = m.requireDouble(0),
                y = m.requireDouble(1),
                width = m.requireDouble(2),
                height = m.requireDouble(3),
            )
        }
    }
}

data class TextInputState(
    val frame: WireRect,
    val caret: WireRect?,
) {
    fun toCbor(): CborValue = CborMapBuilder()
        .put(0, frame.toCbor())
        .putIfPresent(1, caret?.toCbor())
        .build()

    companion object {
        fun fromCbor(value: CborValue): TextInputState = value.decodeMap { m ->
            TextInputState(
                frame = m.requireObject(0, WireRect::fromCbor),
                caret = m.optionalObject(1, WireRect::fromCbor),
            )
        }
    }
}

data class CameraWant(
    val size: DisplaySize,
    val fps: UInt,
    val codecs: List<VideoCodec>,
) {
    fun toCbor(): CborValue = CborMapBuilder()
        .put(0, size.toCbor())
        .put(1, fps)
        .put(2, codecs.map(VideoCodec::toCbor))
        .build()

    companion object {
        fun fromCbor(value: CborValue): CameraWant = value.decodeMap { m ->
            CameraWant(
                size = m.requireObject(0, DisplaySize::fromCbor),
                fps = m.requireUInt(1),
                codecs = m.requireList(2, VideoCodec::fromCbor),
            )
        }
    }
}

data class ClipboardImageInfo(
    val id: String,
    val mime: String,
    val size: UInt,
    val width: UInt? = null,
    val height: UInt? = null,
) {
    fun toCbor(): CborValue = CborMapBuilder()
        .put(0, id)
        .put(1, mime)
        .put(2, size)
        .putIfPresent(3, width)
        .putIfPresent(4, height)
        .build()

    companion object {
        fun fromCbor(value: CborValue): ClipboardImageInfo = value.decodeMap { m ->
            ClipboardImageInfo(
                id = m.requireString(0),
                mime = m.requireString(1),
                size = m.requireUInt(2),
                width = m.optionalUInt(3),
                height = m.optionalUInt(4),
            )
        }
    }
}

data class FileTransferInfo(
    val id: String,
    val name: String,
    val size: ULong,
    val mime: String? = null,
    val sha256: String? = null,
    val chunkSize: UInt = Relay.DEFAULT_FILE_CHUNK_SIZE.toUInt(),
) {
    fun toCbor(): CborValue = CborMapBuilder()
        .put(0, id)
        .put(1, name)
        .put(2, size)
        .putIfPresent(3, mime)
        .putIfPresent(4, sha256)
        .put(5, chunkSize)
        .build()

    companion object {
        fun fromCbor(value: CborValue): FileTransferInfo = value.decodeMap { m ->
            FileTransferInfo(
                id = m.requireString(0),
                name = m.requireString(1),
                size = m.requireULong(2),
                mime = m.optionalString(3),
                sha256 = m.optionalString(4),
                chunkSize = m.requireUInt(5),
            )
        }
    }
}

object TransferId {
    const val MAX_LENGTH = 64

    /** Strictly validates `1..64` ASCII bytes in `[A-Za-z0-9_-]`. */
    fun isValid(value: String): Boolean {
        val bytes = value.toByteArray(Charsets.UTF_8)
        if (bytes.size !in 1..MAX_LENGTH) return false
        return bytes.all { b ->
            val v = b.toInt() and 0xFF
            v in 0x30..0x39 || v in 0x41..0x5A || v in 0x61..0x7A || v == 0x2D || v == 0x5F
        }
    }
}

data class AuthPromptInfo(
    val id: String,
    val kind: AuthPromptKind,
    val appName: String,
    val bundleID: String? = null,
    val reason: String? = null,
) {
    fun toCbor(): CborValue = CborMapBuilder()
        .put(0, id)
        .put(1, kind.toCbor())
        .put(2, appName)
        .putIfPresent(3, bundleID)
        .putIfPresent(4, reason)
        .build()

    companion object {
        fun fromCbor(value: CborValue): AuthPromptInfo = value.decodeMap { m ->
            AuthPromptInfo(
                id = m.requireString(0),
                kind = m.requireObject(1, AuthPromptKind::fromCbor),
                appName = m.requireString(2),
                bundleID = m.optionalString(3),
                reason = m.optionalString(4),
            )
        }
    }
}

data class AudioStreamConfig(
    val profile: AudioProfile,
    val codec: AudioWireCodec,
    val sampleRate: Int,
    val channels: Int,
    val frameDurationMs: Int,
    val bitrate: Int,
    val primingFrames: Int,
    val generation: UByte,
    val deliveryMode: AudioDeliveryMode? = null,
    val muteHostAudio: Boolean? = null,
    val captureSourceRate: Int? = null,
    val capturePath: String? = null,
) {
    fun toCbor(): CborValue = CborMapBuilder()
        .put(0, profile.toCbor())
        .put(1, codec.toCbor())
        .put(2, sampleRate)
        .put(3, channels)
        .put(4, frameDurationMs)
        .put(5, bitrate)
        .put(6, primingFrames)
        .put(7, generation)
        .putIfPresent(8, deliveryMode?.toCbor())
        .putIfPresent(9, muteHostAudio)
        .putIfPresent(10, captureSourceRate)
        .putIfPresent(11, capturePath)
        .build()

    companion object {
        fun fromCbor(value: CborValue): AudioStreamConfig = value.decodeMap { m ->
            AudioStreamConfig(
                profile = m.requireObject(0, AudioProfile::fromCbor),
                codec = m.requireObject(1, AudioWireCodec::fromCbor),
                sampleRate = m.requireInt(2),
                channels = m.requireInt(3),
                frameDurationMs = m.requireInt(4),
                bitrate = m.requireInt(5),
                primingFrames = m.requireInt(6),
                generation = m.requireUByte(7),
                deliveryMode = m.optionalObject(8, AudioDeliveryMode::fromCbor),
                muteHostAudio = m.optionalBoolean(9),
                captureSourceRate = m.optionalInt(10),
                capturePath = m.optionalString(11),
            )
        }
    }
}
