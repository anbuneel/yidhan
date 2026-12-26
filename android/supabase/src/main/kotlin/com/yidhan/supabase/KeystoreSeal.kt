package com.yidhan.supabase

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.security.KeyStore
import java.util.Base64
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * [SessionSeal] with one AES-256-GCM key in the Android Keystore. The key never leaves it, and the app
 * cannot read it either: a copy of the app's files opens nothing on another phone.
 *
 * It needs no fingerprint and works while the phone is locked, because the background send refreshes
 * the session then, and the vault can be opened with the passphrase alone. The vault keys have a key of their own with stricter rules (`KeystoreBiometricStore`).
 *
 * Phones differ in what a broken Keystore throws, unchecked exceptions included, so each call here
 * catches them all. Not thread-safe: [PreferencesSessionStorage] and [PreferencesKeyRecordStorage] call
 * theirs under a lock.
 */
class KeystoreSeal(private val keyName: String = "yidhan-session") : SessionSeal {
    private fun keystore() = KeyStore.getInstance(KEYSTORE).apply { load(null) }

    private fun key(): SecretKey? = keystore().getKey(keyName, null) as? SecretKey

    override fun seal(text: String): String? {
        repeat(TRIES) { tried ->
            // The Keystore is another process, and can be busy.
            if (tried > 0) Thread.sleep(PAUSE_MILLIS)
            // The key may be broken. A new one harms nothing: what the old one sealed is about to be replaced.
            if (tried == TRIES - 1) forget()
            try {
                return encrypt(text)
            } catch (_: Exception) {
            }
        }
        return null
    }

    private fun encrypt(text: String): String {
        val cipher = Cipher.getInstance(TRANSFORMATION).apply { init(Cipher.ENCRYPT_MODE, key() ?: newKey()) }
        val sealed = cipher.doFinal(text.toByteArray())
        return Base64.getEncoder().encodeToString(cipher.iv + sealed)
    }

    private fun newKey(): SecretKey = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE).run {
        init(sessionKeySpec(keyName))
        generateKey()
    }

    override fun open(sealed: String): Unsealed {
        val bytes = try {
            Base64.getDecoder().decode(sealed)
        } catch (_: IllegalArgumentException) {
            return Unsealed.Nothing
        }
        if (bytes.size < IV_BYTES + TAG_BITS / 8) return Unsealed.Nothing
        repeat(TRIES) { tried ->
            if (tried > 0) Thread.sleep(PAUSE_MILLIS)
            try {
                val key = key() ?: return Unsealed.Nothing
                val cipher = Cipher.getInstance(TRANSFORMATION)
                cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(TAG_BITS, bytes, 0, IV_BYTES))
                return Unsealed.Text(String(cipher.doFinal(bytes, IV_BYTES, bytes.size - IV_BYTES)))
            } catch (_: AEADBadTagException) {
                // Damaged, or another key's. That does not pass.
                return Unsealed.Nothing
            } catch (_: Exception) {
            }
        }
        return Unsealed.NotNow
    }

    override fun forget() {
        try {
            keystore().deleteEntry(keyName)
        } catch (_: Exception) {
            // A key left behind opens nothing without what it sealed, and the next one replaces it.
        }
    }

    private companion object {
        const val KEYSTORE = "AndroidKeyStore"
        const val TRANSFORMATION = "AES/GCM/NoPadding"

        /** What the Keystore makes for GCM, always. */
        const val IV_BYTES = 12
        const val TAG_BITS = 128
        const val TRIES = 3
        const val PAUSE_MILLIS = 100L
    }
}

/** The rules the hardware keeps for the key. No match, no unlocked screen and no end are asked for. */
internal fun sessionKeySpec(name: String): KeyGenParameterSpec =
    KeyGenParameterSpec.Builder(name, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
        .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
        .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
        .setKeySize(256)
        .build()
