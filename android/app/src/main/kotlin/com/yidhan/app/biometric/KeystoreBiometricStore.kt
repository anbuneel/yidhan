package com.yidhan.app.biometric

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import androidx.biometric.AuthenticationRequest
import androidx.biometric.AuthenticationRequest.Biometric
import androidx.biometric.AuthenticationResult
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.core.content.edit
import com.yidhan.core.biometric.BiometricAvailability
import com.yidhan.core.biometric.BiometricCopy
import com.yidhan.core.biometric.BiometricItem
import com.yidhan.core.biometric.BiometricItemInfo
import com.yidhan.core.biometric.BiometricKind
import com.yidhan.core.biometric.BiometricRead
import com.yidhan.core.biometric.BiometricStop
import com.yidhan.core.biometric.BiometricStore
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.MasterKey
import java.security.GeneralSecurityException
import java.security.KeyStore
import java.security.ProviderException
import java.security.UnrecoverableKeyException
import java.util.UUID
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * `K` wrapped under an AES key in the Android Keystore. The AES key never leaves the phone's
 * secure hardware, works once for each match of a strong fingerprint or face, and is destroyed
 * when a fingerprint or face is added. There is no way round it with the phone's PIN.
 *
 * The wrap is in the app's private preferences, which Android does not back up
 * (`BackupPolicyTest`). `K` itself is never written and never enters the Keystore.
 */
class KeystoreBiometricStore(context: Context, private val prompter: BiometricPrompter) : BiometricStore {
    private val app = context.applicationContext
    private val preferences = app.getSharedPreferences("biometric", Context.MODE_PRIVATE)
    private val keystore by lazy { KeyStore.getInstance(KEYSTORE).apply { load(null) } }

    override val kind: BiometricKind = run {
        fun has(feature: String) = app.packageManager.hasSystemFeature(feature)
        val face = Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && (has(PackageManager.FEATURE_FACE) || has(PackageManager.FEATURE_IRIS))
        when {
            !face -> BiometricKind.FINGERPRINT
            has(PackageManager.FEATURE_FINGERPRINT) -> BiometricKind.EITHER
            else -> BiometricKind.FACE
        }
    }

    override fun availability(): BiometricAvailability =
        when (BiometricManager.from(app).canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG)) {
            BiometricManager.BIOMETRIC_SUCCESS -> BiometricAvailability.AVAILABLE
            BiometricManager.BIOMETRIC_ERROR_NONE_ENROLLED -> BiometricAvailability.NOT_ENROLLED
            else -> BiometricAvailability.UNAVAILABLE
        }

    private fun item(): BiometricItem? = preferences.getString(ITEM, null)?.let(BiometricItem::parse)

    override fun hasItem(userId: LowercaseUuid) = item()?.info?.userId == userId

    override suspend fun store(keys: MasterKey, info: BiometricItemInfo, mayStore: () -> Boolean): BiometricStop? {
        // A name of its own, so a try that ends late deletes only its own key.
        val keyName = "$KEY_PREFIX${UUID.randomUUID()}"
        var isStored = false
        try {
            val cipher = withContext(Dispatchers.IO) { cipher().apply { init(Cipher.ENCRYPT_MODE, newKey(keyName)) } }
            val allowed = when (val result = prompt(cipher, BiometricCopy.PROMPT_TURN_ON_TITLE, BiometricCopy.PROMPT_CANCEL)) {
                is Prompted.Matched -> result.cipher
                is Prompted.Stopped -> return result.why
            }
            // No wait from here to the store.
            if (!mayStore()) return BiometricStop.CANCELLED
            val text = BiometricItem.seal(keys, info, keyName, allowed).toJson()
            preferences.edit(commit = true) { putString(ITEM, text) }
            isStored = true
            deleteKeys { it != keyName }
            return null
        } catch (_: GeneralSecurityException) {
            return BiometricStop.FAILED
        } catch (_: ProviderException) {
            // What the Keystore throws when the hardware refuses.
            return BiometricStop.FAILED
        } finally {
            if (!isStored) deleteKeys { it == keyName }
        }
    }

    override suspend fun read(userId: LowercaseUuid): BiometricRead {
        val item = item()?.takeIf { it.info.userId == userId } ?: return BiometricRead.Gone
        return try {
            val cipher = withContext(Dispatchers.IO) {
                val key = keystore.getKey(item.keyName, null) as? SecretKey ?: return@withContext null
                cipher().apply { init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(TAG_BITS, item.iv)) }
            } ?: return BiometricRead.Gone
            when (val result = prompt(cipher, BiometricCopy.PROMPT_TITLE, BiometricCopy.PROMPT_USE_PASSPHRASE)) {
                is Prompted.Stopped -> BiometricRead.Stopped(result.why)
                is Prompted.Matched -> BiometricRead.Opened(item.open(result.cipher), item.info)
            }
        } catch (_: KeyPermanentlyInvalidatedException) {
            BiometricRead.Gone
        } catch (_: UnrecoverableKeyException) {
            // How some phones report the same thing.
            BiometricRead.Gone
        } catch (_: AEADBadTagException) {
            // The stored text is damaged.
            BiometricRead.Gone
        } catch (_: GeneralSecurityException) {
            BiometricRead.Stopped(BiometricStop.FAILED)
        } catch (_: ProviderException) {
            BiometricRead.Stopped(BiometricStop.FAILED)
        }
    }

    override fun delete() {
        preferences.edit(commit = true) { remove(ITEM) }
        deleteKeys { true }
    }

    /** Never throws. A key left behind opens nothing without its wrap, and the next delete tries again. */
    private fun deleteKeys(which: (String) -> Boolean) {
        try {
            for (name in keystore.aliases().toList()) if (name.startsWith(KEY_PREFIX) && which(name)) keystore.deleteEntry(name)
        } catch (_: GeneralSecurityException) {
        } catch (_: ProviderException) {
        }
    }

    override fun hasDeclined(userId: LowercaseUuid) = preferences.getBoolean(DECLINED + userId.value, false)

    override fun setDeclined(userId: LowercaseUuid, declined: Boolean) =
        preferences.edit { if (declined) putBoolean(DECLINED + userId.value, true) else remove(DECLINED + userId.value) }

    private sealed interface Prompted {
        class Matched(val cipher: Cipher) : Prompted
        class Stopped(val why: BiometricStop) : Prompted
    }

    private suspend fun prompt(cipher: Cipher, title: String, cancel: String): Prompted {
        val request = AuthenticationRequest.biometricRequest(title, Biometric.Fallback.CustomOption(cancel)) {
            // Strong only, and no PIN: the passphrase is the other way in.
            setMinStrength(Biometric.Strength.Class3(BiometricPrompt.CryptoObject(cipher)))
            setIsConfirmationRequired(false)
        }
        return when (val result = prompter.show(request)) {
            is AuthenticationResult.Success -> result.crypto?.cipher?.let(Prompted::Matched) ?: Prompted.Stopped(BiometricStop.FAILED)
            is AuthenticationResult.Error -> Prompted.Stopped(biometricStop(result.errorCode))
            is AuthenticationResult.CustomFallbackSelected, null -> Prompted.Stopped(BiometricStop.CANCELLED)
        }
    }

    private fun cipher() = Cipher.getInstance("AES/GCM/NoPadding")

    private fun newKey(name: String): SecretKey = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE).run {
        init(biometricKeySpec(name))
        generateKey()
    }

    private companion object {
        const val KEYSTORE = "AndroidKeyStore"
        const val KEY_PREFIX = "yidhan-biometric-"
        const val ITEM = "item"
        const val DECLINED = "declined-"
        const val TAG_BITS = 128
    }
}

/** The rules the hardware keeps for the key. */
internal fun biometricKeySpec(name: String): KeyGenParameterSpec =
    KeyGenParameterSpec.Builder(name, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
        .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
        .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
        .setKeySize(256)
        // With no validity time, which is the default, each use needs its own match, and only a
        // strong fingerprint or face counts.
        .setUserAuthenticationRequired(true)
        .setInvalidatedByBiometricEnrollment(true)
        .apply {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG)
        }
        .build()

/** What a prompt's error code means to the reader. */
internal fun biometricStop(errorCode: Int): BiometricStop = when (errorCode) {
    BiometricPrompt.ERROR_USER_CANCELED, BiometricPrompt.ERROR_CANCELED, BiometricPrompt.ERROR_NEGATIVE_BUTTON, BiometricPrompt.ERROR_TIMEOUT ->
        BiometricStop.CANCELLED
    BiometricPrompt.ERROR_LOCKOUT, BiometricPrompt.ERROR_LOCKOUT_PERMANENT -> BiometricStop.LOCKED_OUT
    else -> BiometricStop.FAILED
}
