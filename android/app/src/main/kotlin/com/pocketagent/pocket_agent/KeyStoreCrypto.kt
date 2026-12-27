package com.pocketagent.pocket_agent

import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** 使用 Android Keystore 的 AES-GCM 主密钥加密敏感串（如 API Key），不落明文。 */
object KeyStoreCrypto {
    private const val ALIAS = "pocket_agent_master_key_v1"
    private const val PREFIX = "enc1:"

    private fun getOrCreateKey(): SecretKey? {
        if (Build.VERSION.SDK_INT < 23) return null
        return try {
            val ks = KeyStore.getInstance("AndroidKeyStore")
            ks.load(null)
            val existing = ks.getKey(ALIAS, null) as? SecretKey
            if (existing != null) return existing
            val kg = KeyGenerator.getInstance(
                KeyProperties.KEY_ALGORITHM_AES,
                "AndroidKeyStore"
            )
            kg.init(
                KeyGenParameterSpec.Builder(
                    ALIAS,
                    KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
                )
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setUserAuthenticationRequired(false)
                    .build()
            )
            kg.generateKey()
        } catch (_: Exception) {
            null
        }
    }

    fun encrypt(plain: String): String? {
        if (plain.isEmpty()) return ""
        val key = getOrCreateKey() ?: return null
        return try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, key)
            val iv = cipher.iv
            val enc = cipher.doFinal(plain.toByteArray(Charsets.UTF_8))
            val merged = ByteArray(iv.size + enc.size)
            System.arraycopy(iv, 0, merged, 0, iv.size)
            System.arraycopy(enc, 0, merged, iv.size, enc.size)
            PREFIX + Base64.encodeToString(merged, Base64.NO_WRAP)
        } catch (_: Exception) {
            null
        }
    }

    fun decrypt(blob: String): String? {
        if (blob.isEmpty()) return ""
        if (!blob.startsWith(PREFIX)) return blob
        if (Build.VERSION.SDK_INT < 23) return null
        return try {
            val raw = Base64.decode(blob.substring(PREFIX.length), Base64.NO_WRAP)
            if (raw.size <= 12) return null
            val iv = raw.copyOfRange(0, 12)
            val body = raw.copyOfRange(12, raw.size)
            val ks = KeyStore.getInstance("AndroidKeyStore")
            ks.load(null)
            val key = ks.getKey(ALIAS, null) as? SecretKey ?: return null
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, iv))
            String(cipher.doFinal(body), Charsets.UTF_8)
        } catch (_: Exception) {
            null
        }
    }
}
