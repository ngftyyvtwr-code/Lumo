package com.pocketagent.pocket_agent

import android.util.Base64
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec

/** Passphrase-protected, authenticated capsules that can move between devices. */
object CapsuleCrypto {
    private const val iterations = 210_000
    private const val keyBits = 256
    private const val tagBits = 128
    private const val aad = "LUMO-CAPSULE-v1"
    private const val maxPlaintextBytes = 256 * 1024

    fun encrypt(plaintext: String, passphrase: String): String {
        validate(passphrase)
        val input = plaintext.toByteArray(Charsets.UTF_8)
        require(input.isNotEmpty() && input.size <= maxPlaintextBytes)
        val salt = ByteArray(16).also { SecureRandom().nextBytes(it) }
        val iv = ByteArray(12).also { SecureRandom().nextBytes(it) }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, deriveKey(passphrase, salt), GCMParameterSpec(tagBits, iv))
        cipher.updateAAD(aad.toByteArray(Charsets.UTF_8))
        val ciphertext = cipher.doFinal(input)
        return listOf(salt, iv, ciphertext).joinToString(".") {
            Base64.encodeToString(it, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)
        }
    }

    fun decrypt(envelope: String, passphrase: String): String {
        validate(passphrase)
        require(envelope.length <= maxPlaintextBytes * 2)
        val parts = envelope.split('.')
        require(parts.size == 3)
        val salt = decode(parts[0])
        val iv = decode(parts[1])
        val ciphertext = decode(parts[2])
        require(salt.size == 16 && iv.size == 12 && ciphertext.size <= maxPlaintextBytes + 16)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, deriveKey(passphrase, salt), GCMParameterSpec(tagBits, iv))
        cipher.updateAAD(aad.toByteArray(Charsets.UTF_8))
        return cipher.doFinal(ciphertext).toString(Charsets.UTF_8)
    }

    private fun deriveKey(passphrase: String, salt: ByteArray): SecretKeySpec {
        val chars = passphrase.toCharArray()
        val spec = PBEKeySpec(chars, salt, iterations, keyBits)
        return try {
            val bytes = SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256")
                .generateSecret(spec).encoded
            SecretKeySpec(bytes, "AES")
        } finally {
            spec.clearPassword()
            chars.fill('\u0000')
        }
    }

    private fun decode(value: String): ByteArray =
        Base64.decode(value, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)

    private fun validate(passphrase: String) {
        require(passphrase.length in 12..128)
    }
}
