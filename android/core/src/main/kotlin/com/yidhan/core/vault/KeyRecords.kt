package com.yidhan.core.vault

import com.yidhan.core.crypto.Base64
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.MasterKey
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/**
 * Where the copy of the account's key records is kept on this phone, encrypted. There is one copy, of
 * one account. No call throws, and none may block the thread it is called on.
 */
interface KeyRecordStorage {
    /** Null when there is none, and when it can no longer be read. Neither says that the account has no vault. */
    suspend fun load(): String?

    /** Puts [text] in place of the last copy. When it cannot be stored, the last copy still goes: it is out of date. */
    suspend fun save(text: String)

    suspend fun delete()
}

/**
 * What an unlock without a connection needs of an account, as the server last gave it
 * (`client-contract.md`, "The copy of the key records").
 *
 * It holds the wrapped key, the salts and the key checks. It never holds the recovery wrap, a
 * passphrase or a key. It is for unlocking only, and never the base for a write.
 */
class KeyRecords private constructor(
    /** What the unlock reads. Any other field of the account is left out. */
    val account: AccountMetadata,
) {
    /** Never prints what is stored. */
    override fun toString() = "KeyRecords"

    fun toJson(): String = JsonObject(
        mapOf("version" to JsonPrimitive(FORMAT), "userId" to JsonPrimitive(account.userId.value), "records" to account.metadata),
    ).toString()

    /**
     * Whether [keys], which these records opened, may stay open now that the server has given [fresh]:
     * they are still the account's keys, and its passphrase has not changed since.
     *
     * A new passphrase wraps the same `K` again, so the key check alone does not show it.
     */
    fun stillHold(keys: MasterKey, fresh: AccountMetadata): Boolean {
        if (fresh.userId != account.userId || !StoredKeyCheck.select(fresh.metadata).verifies(keys, fresh.userId)) return false
        val now = (VaultMetadata.read(fresh.metadata["vault"]) as? VaultMetadata.Read.Valid)?.vault
        val then = (VaultMetadata.read(account.metadata["vault"]) as? VaultMetadata.Read.Valid)?.vault
        return when {
            // Never moved to a vault. No client changes the passphrase of such an account.
            then == null && now == null -> true
            // Another device has moved it, with the passphrase it had. Every change after that counts up.
            then == null -> now!!.wrapVersion == 1 && now.keyCheckVersion == 1
            else -> now != null && now.wrappedKey == then.wrappedKey && now.keyCheckVersion == then.keyCheckVersion
        }
    }

    companion object {
        private const val FORMAT = 1
        private val LEGACY_FIELDS = listOf("encryption_salt", "encryption_key_check", "encryption_key_check_iv", "encryption_key_check_version")

        /**
         * Null for an account that is not set up: there is nothing to unlock. Null too for a salt that is not
         * base64. [MovedMarker] is one: an app from before the table could have stored it here.
         */
        fun of(account: AccountMetadata): KeyRecords? {
            val stored = account.metadata
            if (stored["encryption_salt"].stringValue?.let(Base64::decode)?.isNotEmpty() != true) return null
            val legacy = LEGACY_FIELDS.mapNotNull { field -> (stored[field] as? JsonPrimitive)?.let { field to it } }.toMap()
            // Without the recovery wrap. A vault this build cannot read opens nothing, here or online.
            val vault = (VaultMetadata.read(stored["vault"]) as? VaultMetadata.Read.Valid)?.vault?.let { mapOf("vault" to JsonObject(it.jsonFields)) }
            return KeyRecords(AccountMetadata(account.userId, JsonObject(legacy + vault.orEmpty())))
        }

        /** The copy in [text], or null when it is not [userId]'s, or not one this build can read. */
        fun parse(text: String, userId: LowercaseUuid): KeyRecords? {
            val json = try {
                Json.parseToJsonElement(text) as? JsonObject
            } catch (_: SerializationException) {
                null
            }
            if (json == null || json["version"].positiveInteger != FORMAT || json["userId"].stringValue != userId.value) return null
            return of(AccountMetadata(userId, json["records"] as? JsonObject ?: return null))
        }
    }
}
