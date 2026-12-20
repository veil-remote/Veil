package com.veil.android.network

import android.content.Context
import android.content.SharedPreferences
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Encrypted blob persistence boundary enabling JVM unit tests without `AndroidKeyStore`. */
interface CloudflareCredentialStore {
    fun readBlob(name: String): ByteArray?
    fun writeBlob(name: String, bytes: ByteArray)
    fun deleteBlob(name: String)

    fun readPref(key: String): String?
    fun writePref(key: String, value: String?)
    fun readBoolPref(key: String, default: Boolean = false): Boolean
    fun writeBoolPref(key: String, value: Boolean)
}

/**
 * Shared AES-256-GCM envelope helper used by both AndroidKeyStore production storage and JVM tests.
 */
object AesGcmBlobCodec {
    private const val TRANSFORMATION = "AES/GCM/NoPadding"
    private const val GCM_TAG_BITS = 128

    fun encrypt(plaintext: ByteArray, key: SecretKey): ByteArray {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, key)
        val iv = cipher.iv
        val ciphertext = cipher.doFinal(plaintext)
        return ByteArray(1 + iv.size + ciphertext.size).also { out ->
            out[0] = iv.size.toByte()
            System.arraycopy(iv, 0, out, 1, iv.size)
            System.arraycopy(ciphertext, 0, out, 1 + iv.size, ciphertext.size)
        }
    }

    fun decrypt(blob: ByteArray, key: SecretKey): ByteArray {
        require(blob.size > 1) { "encrypted blob too short" }
        val ivLen = blob[0].toInt() and 0xFF
        require(blob.size > 1 + ivLen) { "encrypted blob truncated" }
        val iv = blob.copyOfRange(1, 1 + ivLen)
        val ciphertext = blob.copyOfRange(1 + ivLen, blob.size)
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(GCM_TAG_BITS, iv))
        return cipher.doFinal(ciphertext)
    }
}

/**
 * Production credential store backed by `AndroidKeyStore` AES-256-GCM (non-biometric so
 * automatic reconnection & background token refresh never block on user prompts).
 */
class AndroidKeyStoreCloudflareStore(context: Context) : CloudflareCredentialStore {
    private val dir = File(context.filesDir, DIR_NAME).apply { mkdirs() }
    private val prefs: SharedPreferences =
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    @Synchronized
    override fun readBlob(name: String): ByteArray? {
        val file = File(dir, "$name.enc")
        if (!file.exists()) return null
        return runCatching {
            AesGcmBlobCodec.decrypt(file.readBytes(), getOrCreateSecretKey())
        }.getOrNull()
    }

    @Synchronized
    override fun writeBlob(name: String, bytes: ByteArray) {
        val encrypted = AesGcmBlobCodec.encrypt(bytes, getOrCreateSecretKey())
        val target = File(dir, "$name.enc")
        val tmp = File(dir, "$name.enc.tmp")
        tmp.writeBytes(encrypted)
        if (!tmp.renameTo(target)) {
            target.writeBytes(encrypted)
            tmp.delete()
        }
    }

    @Synchronized
    override fun deleteBlob(name: String) {
        runCatching { File(dir, "$name.enc").delete() }
        runCatching { File(dir, "$name.enc.tmp").delete() }
    }

    override fun readPref(key: String): String? = prefs.getString(key, null)

    override fun writePref(key: String, value: String?) {
        prefs.edit().apply {
            if (value == null) remove(key) else putString(key, value)
        }.apply()
    }

    override fun readBoolPref(key: String, default: Boolean): Boolean = prefs.getBoolean(key, default)

    override fun writeBoolPref(key: String, value: Boolean) {
        prefs.edit().putBoolean(key, value).apply()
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

    companion object {
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        private const val KEY_ALIAS = "veil_cloudflare_creds_key"
        private const val DIR_NAME = "veil_cloudflare"
        private const val PREFS_NAME = "veil_cloudflare_prefs"
    }
}
