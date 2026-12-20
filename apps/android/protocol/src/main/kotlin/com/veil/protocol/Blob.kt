package com.veil.protocol

import java.io.ByteArrayOutputStream

/**
 * Binary attachment on [RelayChannel.BLOB]: `[kind: u8][keyLen: u16 BE][key UTF-8][data]`
 * (`Protocol/v1.md` §8).
 */
sealed interface Blob {
    data class AppIcon(val path: String, val png: ByteArray) : Blob {
        override fun equals(other: Any?): Boolean =
            this === other || (other is AppIcon && path == other.path && png.contentEquals(other.png))

        override fun hashCode(): Int = 31 * path.hashCode() + png.contentHashCode()
    }

    data class WindowThumbnail(val id: UInt, val jpeg: ByteArray) : Blob {
        override fun equals(other: Any?): Boolean =
            this === other || (other is WindowThumbnail && id == other.id && jpeg.contentEquals(other.jpeg))

        override fun hashCode(): Int = 31 * id.hashCode() + jpeg.contentHashCode()
    }

    data class Preview(val jpeg: ByteArray) : Blob {
        override fun equals(other: Any?): Boolean =
            this === other || (other is Preview && jpeg.contentEquals(other.jpeg))

        override fun hashCode(): Int = jpeg.contentHashCode()
    }

    data class TouchBarPreview(val title: String, val jpeg: ByteArray) : Blob {
        override fun equals(other: Any?): Boolean =
            this === other || (other is TouchBarPreview && title == other.title && jpeg.contentEquals(other.jpeg))

        override fun hashCode(): Int = 31 * title.hashCode() + jpeg.contentHashCode()
    }

    data class ClipboardImage(val id: String, val data: ByteArray) : Blob {
        override fun equals(other: Any?): Boolean =
            this === other || (other is ClipboardImage && id == other.id && data.contentEquals(other.data))

        override fun hashCode(): Int = 31 * id.hashCode() + data.contentHashCode()
    }

    data class FileChunk(val transferID: String, val chunkIndex: UInt, val data: ByteArray) : Blob {
        override fun equals(other: Any?): Boolean =
            this === other || (
                other is FileChunk &&
                    transferID == other.transferID &&
                    chunkIndex == other.chunkIndex &&
                    data.contentEquals(other.data)
                )

        override fun hashCode(): Int {
            var result = transferID.hashCode()
            result = 31 * result + chunkIndex.hashCode()
            result = 31 * result + data.contentHashCode()
            return result
        }
    }

    fun encode(): ByteArray {
        val kind: Int
        val key: String
        val data: ByteArray
        when (this) {
            is AppIcon -> {
                kind = 1
                key = path
                data = png
            }
            is WindowThumbnail -> {
                kind = 2
                key = id.toString()
                data = jpeg
            }
            is Preview -> {
                kind = 3
                key = ""
                data = jpeg
            }
            is TouchBarPreview -> {
                kind = 4
                key = title
                data = jpeg
            }
            is ClipboardImage -> {
                kind = 5
                key = id
                data = this.data
            }
            is FileChunk -> {
                kind = 6
                key = "$transferID:$chunkIndex"
                data = this.data
            }
        }
        val keyBytes = key.toByteArray(Charsets.UTF_8)
        require(keyBytes.size <= UShort.MAX_VALUE.toInt()) { "Blob key exceeds 65535 UTF-8 bytes" }
        val out = ByteArrayOutputStream(3 + keyBytes.size + data.size)
        out.writeU8(kind)
        out.writeU16(keyBytes.size)
        out.write(keyBytes)
        out.write(data)
        return out.toByteArray()
    }

    companion object {
        fun decode(payload: ByteArray): Blob {
            val reader = WireReader(payload, RelayChannel.BLOB)
            val kind = reader.readU8().toInt()
            val keyLength = reader.readU16().toInt()
            val key = reader.readUtf8(keyLength)
            val data = reader.readRest()
            return when (kind) {
                1 -> AppIcon(path = key, png = data)
                2 -> {
                    val id = key.toUIntOrNull()
                    if (id == null || id.toString() != key) throw WireException(RelayChannel.BLOB)
                    WindowThumbnail(id = id, jpeg = data)
                }
                3 -> {
                    if (key.isNotEmpty()) throw WireException(RelayChannel.BLOB)
                    Preview(jpeg = data)
                }
                4 -> TouchBarPreview(title = key, jpeg = data)
                5 -> {
                    if (!TransferId.isValid(key)) throw WireException(RelayChannel.BLOB)
                    ClipboardImage(id = key, data = data)
                }
                6 -> {
                    val parts = key.split(':')
                    if (parts.size != 2) throw WireException(RelayChannel.BLOB)
                    val transferID = parts[0]
                    val indexText = parts[1]
                    val chunkIndex = indexText.toUIntOrNull()
                    if (!TransferId.isValid(transferID) || chunkIndex == null || chunkIndex.toString() != indexText) {
                        throw WireException(RelayChannel.BLOB)
                    }
                    FileChunk(transferID = transferID, chunkIndex = chunkIndex, data = data)
                }
                else -> throw WireException(RelayChannel.BLOB)
            }
        }
    }
}
