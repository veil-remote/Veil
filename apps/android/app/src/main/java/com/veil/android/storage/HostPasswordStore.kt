package com.veil.android.storage

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricManager.Authenticators
import org.json.JSONObject
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Per-host encrypted Mac login password store backed by `AndroidKeyStore` AES-256-GCM.
 *
 * Uses biometric-bound keys when enrolled (`BiometricPrompt.CryptoObject`) and falls back seamlessly
 * to an app-level `AndroidKeyStore` key on devices/emulators without enrolled biometrics so end-to-end
 * testing remains functional. [hasSavedPassword] only inspects ciphertext presence and never prompts.
 */
class HostPasswordStore(private val context: Context) {
    private val storeFile = File(context.filesDir, FILE_NAME)
    private val metaFile = File(context.filesDir, META_FILE_NAME)

    enum class ProtectionMode(val rawValue: String) {
        BIOMETRIC("biometric"),
        APP_KEYSTORE("app"),
    }

    @Synchronized
    fun canUseBiometricAuth(): Boolean {
        val manager = BiometricManager.from(context)
        val authenticators = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Authenticators.BIOMETRIC_STRONG or Authenticators.DEVICE_CREDENTIAL
        } else {
            Authenticators.BIOMETRIC_WEAK
        }
        return manager.canAuthenticate(authenticators) == BiometricManager.BIOMETRIC_SUCCESS
    }

    fun biometryDisplayName(): String =
        if (canUseBiometricAuth()) "指纹 / 生物识别" else "生物识别"

    /** Per-host biometric auto-unlock flag (defaults to `true`, readable without touching Keystore). */
    @Synchronized
    fun isBiometricUnlockEnabled(hostKey: String): Boolean {
        val normalized = normalizeHostKey(hostKey)
        if (normalized.isEmpty()) return true
        val entry = loadMetaMap().optJSONObject(normalized) ?: return true
        return entry.optBoolean("biometricEnabled", true)
    }

    @Synchronized
    fun setBiometricUnlockEnabled(hostKey: String, enabled: Boolean) {
        val normalized = normalizeHostKey(hostKey)
        if (normalized.isEmpty()) return
        val map = loadMetaMap()
        val entry = map.optJSONObject(normalized) ?: JSONObject()
        entry.put("biometricEnabled", enabled)
        map.put(normalized, entry)
        persistFile(metaFile, map)
    }

    /** Clears both encrypted password ciphertext and per-host biometric preference. */
    @Synchronized
    fun clearHostData(hostKey: String) {
        clearPassword(hostKey)
        val normalized = normalizeHostKey(hostKey)
        val meta = loadMetaMap()
        if (meta.has(normalized)) {
            meta.remove(normalized)
            persistFile(metaFile, meta)
        }
    }

    /** Metadata-only presence check — never touches Keystore or shows a biometric prompt. */
    @Synchronized
    fun hasSavedPassword(hostKey: String): Boolean {
        val normalized = normalizeHostKey(hostKey)
        if (normalized.isEmpty()) return false
        return loadMap().has(normalized)
    }

    @Synchronized
    fun savedProtectionMode(hostKey: String): ProtectionMode? {
        val entry = loadMap().optJSONObject(normalizeHostKey(hostKey)) ?: return null
        return if (entry.optString("mode") == ProtectionMode.BIOMETRIC.rawValue) {
            ProtectionMode.BIOMETRIC
        } else {
            ProtectionMode.APP_KEYSTORE
        }
    }

    @Synchronized
    fun createEncryptCipherForBiometric(): Cipher? {
        if (!canUseBiometricAuth()) return null
        return runCatching {
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(Cipher.ENCRYPT_MODE, getOrCreateKey(biometric = true))
            cipher
        }.getOrNull()
    }

    @Synchronized
    fun createDecryptCipherForBiometric(hostKey: String): Cipher? {
        val entry = loadMap().optJSONObject(normalizeHostKey(hostKey)) ?: return null
        if (entry.optString("mode") != ProtectionMode.BIOMETRIC.rawValue) return null
        val iv = runCatching { Base64.decode(entry.optString("iv"), Base64.NO_WRAP) }.getOrNull() ?: return null
        return runCatching {
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(Cipher.DECRYPT_MODE, getOrCreateKey(biometric = true), GCMParameterSpec(GCM_TAG_BITS, iv))
            cipher
        }.getOrNull()
    }

    @Synchronized
    fun saveWithBiometricCipher(hostKey: String, password: String, cipher: Cipher) {
        val normalized = normalizeHostKey(hostKey)
        require(normalized.isNotEmpty()) { "hostKey must not be empty" }
        val ciphertext = cipher.doFinal(password.toByteArray(Charsets.UTF_8))
        val entry = JSONObject()
            .put("mode", ProtectionMode.BIOMETRIC.rawValue)
            .put("iv", Base64.encodeToString(cipher.iv, Base64.NO_WRAP))
            .put("data", Base64.encodeToString(ciphertext, Base64.NO_WRAP))
        val map = loadMap().put(normalized, entry)
        persistMap(map)
    }

    @Synchronized
    fun readWithBiometricCipher(hostKey: String, cipher: Cipher): String? {
        val entry = loadMap().optJSONObject(normalizeHostKey(hostKey)) ?: return null
        if (entry.optString("mode") != ProtectionMode.BIOMETRIC.rawValue) return null
        val data = runCatching { Base64.decode(entry.optString("data"), Base64.NO_WRAP) }.getOrNull() ?: return null
        return runCatching { String(cipher.doFinal(data), Charsets.UTF_8) }.getOrNull()
    }

    /** Saves password using app-level `AndroidKeyStore` encryption (emulator / non-biometric fallback). */
    @Synchronized
    fun savePasswordAppFallback(hostKey: String, password: String) {
        val normalized = normalizeHostKey(hostKey)
        require(normalized.isNotEmpty()) { "hostKey must not be empty" }
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, getOrCreateKey(biometric = false))
        val ciphertext = cipher.doFinal(password.toByteArray(Charsets.UTF_8))
        val entry = JSONObject()
            .put("mode", ProtectionMode.APP_KEYSTORE.rawValue)
            .put("iv", Base64.encodeToString(cipher.iv, Base64.NO_WRAP))
            .put("data", Base64.encodeToString(ciphertext, Base64.NO_WRAP))
        val map = loadMap().put(normalized, entry)
        persistMap(map)
    }

    /** Reads password saved under app-level fallback mode; returns `null` for biometric-protected entries. */
    @Synchronized
    fun readPasswordAppFallback(hostKey: String): String? {
        val entry = loadMap().optJSONObject(normalizeHostKey(hostKey)) ?: return null
        if (entry.optString("mode") != ProtectionMode.APP_KEYSTORE.rawValue) return null
        val iv = runCatching { Base64.decode(entry.optString("iv"), Base64.NO_WRAP) }.getOrNull() ?: return null
        val data = runCatching { Base64.decode(entry.optString("data"), Base64.NO_WRAP) }.getOrNull() ?: return null
        return runCatching {
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(Cipher.DECRYPT_MODE, getOrCreateKey(biometric = false), GCMParameterSpec(GCM_TAG_BITS, iv))
            String(cipher.doFinal(data), Charsets.UTF_8)
        }.getOrNull()
    }

    @Synchronized
    fun clearPassword(hostKey: String) {
        val normalized = normalizeHostKey(hostKey)
        val map = loadMap()
        if (map.has(normalized)) {
            map.remove(normalized)
            persistMap(map)
        }
    }

    private fun getOrCreateKey(biometric: Boolean): SecretKey {
        val alias = if (biometric) BIOMETRIC_KEY_ALIAS else APP_KEY_ALIAS
        val ks = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        (ks.getKey(alias, null) as? SecretKey)?.let { return it }

        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        val builder = KeyGenParameterSpec.Builder(
            alias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setUserAuthenticationRequired(biometric)
        if (biometric) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                builder.setUserAuthenticationParameters(
                    0,
                    KeyProperties.AUTH_BIOMETRIC_STRONG or KeyProperties.AUTH_DEVICE_CREDENTIAL,
                )
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                builder.setInvalidatedByBiometricEnrollment(true)
            }
        }
        generator.init(builder.build())
        return generator.generateKey()
    }

    private fun loadMap(): JSONObject = loadJsonFile(storeFile)

    private fun loadMetaMap(): JSONObject = loadJsonFile(metaFile)

    private fun loadJsonFile(file: File): JSONObject {
        if (!file.exists()) return JSONObject()
        return runCatching { JSONObject(file.readText(Charsets.UTF_8)) }.getOrElse { JSONObject() }
    }

    private fun persistMap(map: JSONObject) = persistFile(storeFile, map)

    private fun persistFile(file: File, map: JSONObject) {
        val tmp = File(file.parentFile, "${file.name}.tmp")
        tmp.writeText(map.toString(), Charsets.UTF_8)
        if (!tmp.renameTo(file)) {
            file.writeText(map.toString(), Charsets.UTF_8)
            tmp.delete()
        }
    }

    private fun normalizeHostKey(raw: String): String = raw.trim().lowercase()

    companion object {
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        private const val BIOMETRIC_KEY_ALIAS = "veil_host_password_biometric_key"
        private const val APP_KEY_ALIAS = "veil_host_password_app_key"
        private const val FILE_NAME = "veil_host_passwords.json"
        private const val META_FILE_NAME = "veil_host_password_meta.json"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val GCM_TAG_BITS = 128
    }
}
