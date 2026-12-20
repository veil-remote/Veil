package com.veil.protocol

/**
 * Helpers for the opt-in `"veil-ext/1"` capability probe carried over [RelayChannel.BOTTLE]
 * (`Protocol/v1.md` §4) so v0.1.4 hosts ignore it silently while Veil hosts reply with extended features.
 */
object VeilExtensions {
    const val PROBE_TEXT: String = Relay.EXTENSION_PROBE_TEXT
    private const val REPLY_PREFIX: String = "${Relay.EXTENSION_PROBE_TEXT}:"

    /** Constructs the opt-in `"veil-ext/1"` probe frame to send after `hello`. */
    fun probeFrame(): RelayFrame =
        RelayFrame(RelayChannel.BOTTLE, PROBE_TEXT.toByteArray(Charsets.UTF_8))

    /** Encodes extended feature tokens into `"veil-ext/1:token1,token2,..."`. */
    fun encodeExtensionBottle(features: List<HostFeature>): String {
        val tokens = features.mapNotNull(HostFeature::extensionBottleToken)
        return "$REPLY_PREFIX${tokens.joinToString(",")}"
    }

    /**
     * Parses a `"veil-ext/1:..."` bottle reply into known [HostFeature] values.
     * Unknown future tokens are ignored; returns `null` for non-extension bottles.
     */
    fun decodeExtensionBottle(text: String): List<HostFeature>? {
        if (!text.startsWith(REPLY_PREFIX)) return null
        val rest = text.substring(REPLY_PREFIX.length)
        if (rest.isEmpty()) return emptyList()
        return rest.split(',').mapNotNull(HostFeature::fromExtensionBottleToken)
    }

    /** Parses a raw [RelayChannel.BOTTLE] UTF-8 payload as an extension reply, or `null` if invalid/unrelated. */
    fun decodeExtensionBottle(payload: ByteArray): List<HostFeature>? {
        val text = decodeStrictUtf8(payload) ?: return null
        return decodeExtensionBottle(text)
    }
}
