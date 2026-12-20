package com.veil.android.storage

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import uniffi.pinnace_ffi.Identity
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Generates and persists the device's P-256 identity DER (`certificate` + `privateKey`) encrypted with
 * a non-biometric `AndroidKeyStore` AES-256-GCM key so automatic reconnection never blocks on auth.
 */
class DeviceIdentityStore(context: Context) {
    private val storageFile = File(context.filesDir, FILE_NAME)
    private var cached: Identity? = null

    @Synchronized
    fun loadOrCreate(): Identity {
        cached?.let { return it }

        if (storageFile.exists()) {
            val loaded = runCatching {
                val blob = storageFile.readBytes()
                val plaintext = decrypt(blob)
                val (cert, key) = unpackDerPair(plaintext)
                Identity.fromDer(cert, key)
            }.getOrNull()
            if (loaded != null) {
                cached = loaded
                return loaded
            }
        }

        val generated = Identity.generate()
        val packed = packDerPair(generated.certificate(), generated.privateKey())
        val encrypted = encrypt(packed)
        writeAtomically(storageFile, encrypted)
        cached = generated
        return generated
    }

    private fun getOrCreateSecretKey(): SecretKey {
        val ks = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        (ks.getKey(KEY_ALIAS, null) as? SecretKey)?.let { return it }

        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        val spec = KeyGenParameterSpec.Builder(
            KEY_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setUserAuthenticationRequired(false)
            .build()
        generator.init(spec)
        return generator.generateKey()
    }

    private fun encrypt(plaintext: ByteArray): ByteArray {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, getOrCreateSecretKey())
        val iv = cipher.iv
        val ciphertext = cipher.doFinal(plaintext)
        return ByteArray(1 + iv.size + ciphertext.size).also { out ->
            out[0] = iv.size.toByte()
            System.arraycopy(iv, 0, out, 1, iv.size)
            System.arraycopy(ciphertext, 0, out, 1 + iv.size, ciphertext.size)
        }
    }

    private fun decrypt(blob: ByteArray): ByteArray {
        require(blob.size > 1) { "identity blob too short" }
        val ivLen = blob[0].toInt() and 0xFF
        require(blob.size > 1 + ivLen) { "identity blob truncated" }
        val iv = blob.copyOfRange(1, 1 + ivLen)
        val ciphertext = blob.copyOfRange(1 + ivLen, blob.size)
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, getOrCreateSecretKey(), GCMParameterSpec(GCM_TAG_BITS, iv))
        return cipher.doFinal(ciphertext)
    }

    private fun packDerPair(cert: ByteArray, privateKey: ByteArray): ByteArray {
        val out = ByteArrayOutputStream(8 + cert.size + privateKey.size)
        out.write(ByteBuffer.allocate(4).putInt(cert.size).array())
        out.write(cert)
        out.write(ByteBuffer.allocate(4).putInt(privateKey.size).array())
        out.write(privateKey)
        return out.toByteArray()
    }

    private fun unpackDerPair(packed: ByteArray): Pair<ByteArray, ByteArray> {
        val buf = ByteBuffer.wrap(packed)
        val certLen = buf.int
        require(certLen in 1..buf.remaining()) { "invalid certificate length" }
        val cert = ByteArray(certLen).also { buf.get(it) }
        val keyLen = buf.int
        require(keyLen in 1..buf.remaining()) { "invalid key length" }
        val key = ByteArray(keyLen).also { buf.get(it) }
        require(!buf.hasRemaining()) { "trailing identity bytes" }
        return cert to key
    }

    private fun writeAtomically(target: File, bytes: ByteArray) {
        val tmp = File(target.parentFile, "${target.name}.tmp")
        tmp.writeBytes(bytes)
        if (!tmp.renameTo(target)) {
            target.writeBytes(bytes)
            tmp.delete()
        }
    }

    companion object {
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        private const val KEY_ALIAS = "veil_device_identity_key"
        private const val FILE_NAME = "veil_identity.enc"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val GCM_TAG_BITS = 128
    }
}
