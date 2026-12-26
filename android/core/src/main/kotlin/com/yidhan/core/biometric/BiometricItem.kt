package com.yidhan.core.biometric

import com.yidhan.core.crypto.Base64
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.MasterKey
import com.yidhan.core.crypto.SecureBytes
import com.yidhan.core.vault.AccountMetadata
import com.yidhan.core.vault.StoredKeyCheck
import com.yidhan.core.vault.VaultMetadata
import com.yidhan.core.vault.positiveInteger
import com.yidhan.core.vault.stringValue
import java.security.GeneralSecurityException
import javax.crypto.Cipher
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/** Whose `K` is stored, and which key check it passed. */
data class BiometricItemInfo(
    val userId: LowercaseUuid,
    /** `vault.keyCheckVersion` when `K` was stored. It rises with every passphrase change. */
    val keyCheckVersion: Int,
) {
    /**
     * Whether [keys], read back from an item with this info, may open the vault. [fresh] is a
     * read made after the prompt.
     *
     * A passphrase change wraps the same `K` again, so the key check still verifies afterwards
     * and only the version shows the change.
     */
    fun mayUnlock(keys: MasterKey, fresh: AccountMetadata): Boolean = of(keys, fresh) == this

    /** Binds the wrap to its user and version, so neither can be changed in the stored text. */
    internal val aad get() = "yidhan-biometric:${userId.value}:$keyCheckVersion:v${BiometricItem.FORMAT}".encodeToByteArray()

    companion object {
        /**
         * What to store beside [keys]: null when they do not open the key check of the vault in
         * [account], or when the account has no vault this build can read.
         */
        fun of(keys: MasterKey, account: AccountMetadata): BiometricItemInfo? {
            val read = VaultMetadata.read(account.metadata["vault"])
            if (read !is VaultMetadata.Read.Valid || !StoredKeyCheck.select(account.metadata).verifies(keys, account.userId)) return null
            return BiometricItemInfo(account.userId, read.vault.keyCheckVersion)
        }
    }
}

/**
 * `K` wrapped under a key that stays in the phone's secure hardware and works only after a
 * fingerprint or face. This is what the app stores. Without that key it opens nothing.
 */
class BiometricItem private constructor(
    val info: BiometricItemInfo,
    /** The hardware key's name. */
    val keyName: String,
    val iv: ByteArray,
    private val wrappedKey: ByteArray,
) {
    /** Opens the wrap with [cipher], which the prompt has just allowed. The caller owns the key. */
    @Throws(GeneralSecurityException::class)
    fun open(cipher: Cipher): MasterKey {
        cipher.updateAAD(info.aad)
        val opened = SecureBytes.owning(cipher.doFinal(wrappedKey))
        if (opened.size != MasterKey.BYTES) {
            opened.wipe()
            throw GeneralSecurityException("Not a wrapped key")
        }
        return MasterKey.owning(opened)
    }

    fun toJson(): String = JsonObject(
        mapOf(
            "version" to JsonPrimitive(FORMAT),
            "userId" to JsonPrimitive(info.userId.value),
            "keyCheckVersion" to JsonPrimitive(info.keyCheckVersion),
            "keyName" to JsonPrimitive(keyName),
            "iv" to JsonPrimitive(Base64.encode(iv)),
            "wrappedKey" to JsonPrimitive(Base64.encode(wrappedKey)),
        ),
    ).toString()

    companion object {
        internal const val FORMAT = 1

        /** Wraps [keys] with [cipher], which the prompt has just allowed. The cipher chose its own IV. */
        @Throws(GeneralSecurityException::class)
        fun seal(keys: MasterKey, info: BiometricItemInfo, keyName: String, cipher: Cipher): BiometricItem {
            cipher.updateAAD(info.aad)
            val wrapped = keys.withBytes { cipher.doFinal(it) }
            return BiometricItem(info, keyName, cipher.iv, wrapped)
        }

        /** Null for text this build cannot read, which then counts as no item. */
        fun parse(text: String): BiometricItem? {
            val json = try {
                Json.parseToJsonElement(text) as? JsonObject
            } catch (_: SerializationException) {
                null
            }
            if (json == null || json["version"].positiveInteger != FORMAT) return null
            return BiometricItem(
                BiometricItemInfo(
                    LowercaseUuid.parse(json["userId"].stringValue ?: return null) ?: return null,
                    json["keyCheckVersion"].positiveInteger ?: return null,
                ),
                json["keyName"].stringValue ?: return null,
                Base64.decode(json["iv"].stringValue ?: return null) ?: return null,
                Base64.decode(json["wrappedKey"].stringValue ?: return null) ?: return null,
            )
        }
    }
}
