package com.yidhan.core.vault

import com.yidhan.core.crypto.LowercaseUuid
import kotlinx.serialization.json.JsonObject

/** One read of the signed-in account: who it is and its `user_metadata`, untyped. */
data class AccountMetadata(
    val userId: LowercaseUuid,
    /** `user_metadata` as the server returned it. An account with none has an empty object. */
    val metadata: JsonObject,
) {
    /** Never prints what is stored. */
    override fun toString() = "AccountMetadata"
}

/**
 * Reads account metadata from the server. It has no way to write, so a procedure that takes
 * only a reader cannot change the account.
 */
interface AccountMetadataReader {
    /**
     * A fresh read (`supabase.auth.getUser()`), never a cached session. A procedure calls
     * this immediately before every write and again after it.
     */
    suspend fun readAccount(): AccountMetadata
}

/**
 * Reads and writes account metadata. The one adapter the vault goes through, so moving the
 * vault out of `user_metadata` (roadmap 136) changes one file.
 */
interface AccountMetadataStore : AccountMetadataReader {
    /**
     * `supabase.auth.updateUser({ data: patch })`. The server merges the patch into
     * `user_metadata` one top-level key at a time: a key in the patch replaces that key
     * whole, and every other key stays. So a patch that carries `vault` must carry the whole
     * vault object, unknown fields included.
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

        /** A write was already sent, so the server may hold it. Retry it; do not replace it. */
        WRITE_ALREADY_SENT,
    }
}

/** The server's current vault for an account, raw and typed. */
internal class FreshVault private constructor(
    /** `user_metadata.vault` as stored. Writes merge into this. */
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
