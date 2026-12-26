package com.yidhan.core.crypto

import java.security.GeneralSecurityException
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/** Why [AesGcm] refused. No message says more than this, and none carries data. */
class AesGcmException(val reason: Reason) : GeneralSecurityException(reason.name) {
    enum class Reason {
        /** The key is not 32 bytes. A 16-byte key is valid AES, so the platform would take it. */
        INVALID_KEY_LENGTH,

        /** The IV is not 12 bytes. The platform takes other lengths. */
        INVALID_IV_LENGTH,

        /** Shorter than a tag. */
        CIPHERTEXT_TOO_SHORT,

        /** Wrong key, wrong AAD, or changed bytes. */
        AUTHENTICATION_FAILED,
    }
}

/**
 * AES-256-GCM in the contract's wire format: `ciphertext || 16-byte tag` in one field, the
 * 12-byte IV in another. `Cipher.doFinal` returns and takes exactly that, so nothing here
 * splits or reorders bytes.
 */
object AesGcm {
    const val KEY_BYTES = 32
    const val IV_BYTES = 12
    const val TAG_BYTES = 16

    private val random = SecureRandom()

    /** A fresh random IV. Never reuse one under the same key. */
    internal fun randomIv(): ByteArray = ByteArray(IV_BYTES).also(random::nextBytes)

    /** Encrypts and returns `ciphertext || tag`. */
    internal fun seal(plaintext: ByteArray, key: ByteArray, iv: ByteArray, aad: ByteArray): ByteArray =
        run(Cipher.ENCRYPT_MODE, plaintext, key, iv, aad)

    /** Opens `ciphertext || tag`. */
    internal fun open(sealed: ByteArray, key: ByteArray, iv: ByteArray, aad: ByteArray): ByteArray =
        run(Cipher.DECRYPT_MODE, sealed, key, iv, aad)

    private fun run(mode: Int, input: ByteArray, key: ByteArray, iv: ByteArray, aad: ByteArray): ByteArray {
        if (key.size != KEY_BYTES) throw AesGcmException(AesGcmException.Reason.INVALID_KEY_LENGTH)
        if (iv.size != IV_BYTES) throw AesGcmException(AesGcmException.Reason.INVALID_IV_LENGTH)
        if (mode == Cipher.DECRYPT_MODE && input.size < TAG_BYTES) {
            throw AesGcmException(AesGcmException.Reason.CIPHERTEXT_TOO_SHORT)
        }
        try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(mode, SecretKeySpec(key, "AES"), GCMParameterSpec(TAG_BYTES * 8, iv))
            if (aad.isNotEmpty()) cipher.updateAAD(aad)
            return cipher.doFinal(input)
        } catch (_: GeneralSecurityException) {
            throw AesGcmException(AesGcmException.Reason.AUTHENTICATION_FAILED)
        }
    }
}
