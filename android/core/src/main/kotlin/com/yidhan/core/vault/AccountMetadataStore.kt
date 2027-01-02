package com.yidhan.core.vault

import com.yidhan.core.crypto.LowercaseUuid
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/**
 * One read of the signed-in account: who it is and its key records, untyped. They are the `data` of
 * its row in `account_vaults`, under the names they had in `user_metadata` before that.
 */
data class AccountMetadata(
    val userId: LowercaseUuid,
    /** As the server returned it. Empty for an account that is not set up, and only then. */
    val metadata: JsonObject,
) {
    /** Never prints what is stored. */
    override fun toString() = "AccountMetadata"
}

/**
 * What `user_metadata` holds for an account whose key records are in `account_vaults`. An app from
 * before the table reads it, and does not take the account for a new one. It holds no key material, and
 * is never key records.
 */
object MovedMarker {
    const val SALT = "moved"
    val fields = JsonObject(
        mapOf("encryption_salt" to JsonPrimitive(SALT), "vault" to JsonObject(mapOf("version" to JsonPrimitive(2)))),
    )

    /** Whether [userMetadata] says that the account has a key: the marker does, and so does what an old app wrote. */
    fun saysSetUp(userMetadata: JsonObject) = listOf("encryption_salt", "vault").any { (userMetadata[it] ?: JsonNull) !is JsonNull }
}

/**
 * Reads the account's key records from the server. It has no way to write, so a procedure that takes
 * only a reader cannot change the account.
 */
interface AccountMetadataReader {
    /**
     * A fresh read, never a cached one. A procedure calls this immediately before every write and
     * again after it. It throws when the server did not answer, and when the answer is neither the
     * records nor "not set up": a failed read never looks like a new account.
     */
    suspend fun readAccount(): AccountMetadata
}

/** Reads and writes the account's key records. The one adapter the vault goes through. */
interface AccountMetadataStore : AccountMetadataReader {
    /**
     * Replaces the records of the last [readAccount] with the same ones and [patch] over them, one
     * top-level key at a time: a key in the patch replaces that key whole, and every other key
     * stays. So a patch that carries `vault` must carry the whole vault object, unknown fields
     * included.
     *
     * When another device wrote since that read, nothing is written, and it throws
     * [VaultProcedureException.Reason.CHANGED_ELSEWHERE], or [VaultProcedureException.Reason.ALREADY_SET_UP]
     * for a setup.
     */
    suspend fun writeMetadata(patch: JsonObject)
}

/**
 * Why a vault procedure stopped. An exception thrown by the store itself (no network, a
 * rejected write) passes through unchanged.
 */
class VaultProcedureException(val reason: Reason) : Exception(reason.name) {
    enum class Reason {
        /** The signed-in account is not the one the procedure started with. */
        ACCOUNT_CHANGED,

        /** The account has no usable vault. */
        NOT_READY,

        /**
         * The vault or the recovery wrap changed on another device since it was read.
         * Nothing was written. Unlock again.
         */
        CHANGED_ELSEWHERE,

        /** A recovery key exists and the caller did not ask to replace it. */
        RECOVERY_KEY_EXISTS,

        /** The account was set up on another device first. Nothing was written. */
        ALREADY_SET_UP,

        /**
         * The stored vault or recovery wrap is unsupported or malformed. This build cannot
         * read it, so it never writes over it.
         */
        UNREADABLE_STORED_VALUE,

        /** The key in hand does not open the key check it must open. */
        KEYS_DO_NOT_VERIFY,

        /** A wrap just built did not open again to the same key. Nothing was written. */
        SELF_CHECK_FAILED,

        /** The write was sent, but a read-back does not show it. */
        NOT_PERSISTED,

        /** The procedure was put away before it finished. */
        DISCARDED,

        /** This build is below `schema_version.min_android_version`. Update before making this change. */
        CLIENT_OUTDATED,

        /** A write was already sent, so the server may hold it. Retry it; do not replace it. */
        WRITE_ALREADY_SENT,

        /** A setup without a recovery key was asked for, over a passphrase the app did not suggest. */
        NOT_SUGGESTED,

        /** This setup has no recovery key, and never gets one. One can be made once it is done. */
        SET_UP_WITHOUT_RECOVERY_KEY,
    }
}

/** The server's current vault for an account, raw and typed. */
internal class FreshVault private constructor(
    /** `vault` as stored. Writes merge into this. */
    val raw: JsonObject,
    val vault: VaultMetadata,
) {
    companion object {
        /** Reads fresh and requires the same user and a valid vault (`readFreshVault`). */
        suspend fun read(reader: AccountMetadataReader, userId: LowercaseUuid): FreshVault {
            val raw = reader.readAccountOf(userId).metadata["vault"]
            val read = VaultMetadata.read(raw)
            if (raw !is JsonObject || read !is VaultMetadata.Read.Valid) {
                throw VaultProcedureException(VaultProcedureException.Reason.NOT_READY)
            }
            return FreshVault(raw, read.vault)
        }
    }
}

/** A fresh read that must still be [userId]'s account. */
internal suspend fun AccountMetadataReader.readAccountOf(userId: LowercaseUuid): AccountMetadata {
    val account = readAccount()
    if (account.userId != userId) throw VaultProcedureException(VaultProcedureException.Reason.ACCOUNT_CHANGED)
    return account
}
