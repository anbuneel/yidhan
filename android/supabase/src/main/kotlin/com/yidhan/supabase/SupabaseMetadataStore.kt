package com.yidhan.supabase

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.session.AuthGatewayException
import com.yidhan.core.vault.AccountMetadata
import com.yidhan.core.vault.AccountMetadataReader
import com.yidhan.core.vault.AccountMetadataStore
import com.yidhan.core.vault.RecoveryWrapMetadata
import com.yidhan.core.vault.VaultMetadata
import com.yidhan.core.vault.VaultProcedureException
import com.yidhan.core.vault.isTruthy
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/** Why the store refused a write before sending it. Nothing was written: the caller has a bug. */
class MetadataStoreRefusal(val reason: Reason) : IllegalStateException(reason.name) {
    enum class Reason {
        /** The patch names a field this store's procedure does not write. */
        FIELD_NOT_WRITABLE,

        /** The procedure did not read the account through this store before writing. */
        NO_READ_BEFORE_WRITE,

        /** The patch would drop a field of the stored vault that this build does not know. */
        UNKNOWN_FIELD_DROPPED,

        /** The vault in the patch does not read as a complete vault. */
        INCOMPLETE_VAULT,

        /**
         * The patch would drop or change the stored recovery wrap, and not with a valid one at
         * the next `recoveryVersion`. The reader's recovery key would stop opening the vault.
         */
        RECOVERY_WRAP_LOST,

        /** The patch would lower `wrapVersion` or `keyCheckVersion`. */
        COUNTER_LOWERED,
    }
}

/**
 * [AccountMetadataStore] over the auth server. The one write is `PUT /auth/v1/user`.
 *
 * The vault procedures in `core` already read fresh, compare and read back. This store checks
 * the same rules again at the wire, so a bug in a procedure cannot reach the server
 * (`client-contract.md`, "Metadata writes"):
 *
 * 1. Read fresh before a write.
 * 2. Compare what is expected.
 * 3. Write only the fields the procedure names.
 * 4. Read back and confirm.
 * 5. Never write over a value this build cannot read, and keep every field it does not know.
 *
 * And two rules every procedure already keeps: a stored recovery wrap stays as it is or gives
 * way to a valid one at the next `recoveryVersion`, and no counter goes down.
 *
 * Make one for each run of a procedure. It serves one user: a read that returns anyone else
 * throws [VaultProcedureException.Reason.ACCOUNT_CHANGED].
 */
internal class SupabaseMetadataStore(
    private val api: AuthApi,
    private val sessions: AuthSessions,
    private val reader: AccountMetadataReader,
    private val userId: LowercaseUuid,
    private val purpose: Purpose,
    private val mayWrite: suspend () -> Boolean,
) : AccountMetadataStore {
    enum class Purpose(val fields: Set<String>) {
        /** The migration, the key-check upgrade and the re-wrap. */
        VAULT(VAULT_FIELDS),

        /** New account setup, into an account with no `encryption_salt` and no vault. */
        SETUP(VAULT_FIELDS + setOf("encryption_salt", "encryption_version")),
    }

    /** What the procedure decided from: its last read. One read allows one write. */
    @Volatile
    private var decidedFrom: AccountMetadata? = null

    override suspend fun readAccount(): AccountMetadata = freshRead().also { decidedFrom = it }

    override suspend fun writeMetadata(patch: JsonObject) {
        // Rule 3.
        if (patch.isEmpty() || !purpose.fields.containsAll(patch.keys)) refuse(MetadataStoreRefusal.Reason.FIELD_NOT_WRITABLE)
        // Rule 1: the procedure decided from a read through this store.
        val expected = decidedFrom ?: refuse(MetadataStoreRefusal.Reason.NO_READ_BEFORE_WRITE)
        decidedFrom = null

        // Rule 1 again, at the wire.
        val stored = freshRead().metadata
        // Before rule 2, so a salt or a vault from another device always reads as "set up
        // elsewhere".
        if (purpose == Purpose.SETUP) {
            val isNew = !stored["encryption_salt"].isTruthy && VaultMetadata.read(stored["vault"]) is VaultMetadata.Read.Absent
            if (!isNew) stop(VaultProcedureException.Reason.ALREADY_SET_UP)
        }
        // Rule 2: every field the patch replaces is still what the procedure saw.
        if (patch.keys.any { !storedEqual(stored[it], expected.metadata[it]) }) stop(VaultProcedureException.Reason.CHANGED_ELSEWHERE)
        checkVault(patch, stored)

        // The token decides which account the server writes to.
        val session = sessions.live()
        if (session.userId != userId) stop(VaultProcedureException.Reason.ACCOUNT_CHANGED)
        // A lock or a sign-out since the procedure started. Nothing waits between this and
        // sending.
        currentCoroutineContext().ensureActive()
        if (!mayWrite()) stop(VaultProcedureException.Reason.DISCARDED)
        val reply = try {
            api.updateMetadata(session.accessToken, patch)
        } catch (_: AuthGatewayException) {
            // The server may have it and only the answer was lost, so this is not "nothing
            // changed". A retry reads fresh and recognises a write that landed.
            stop(VaultProcedureException.Reason.NOT_PERSISTED)
        }
        if (!reply.isSuccess) throw serverError()

        // Rule 4. The write may have landed, so a read that fails here is "not confirmed".
        val after = try {
            freshRead().metadata
        } catch (error: AuthGatewayException) {
            if (error.reason == AuthGatewayException.Reason.SESSION_REJECTED) throw error
            stop(VaultProcedureException.Reason.NOT_PERSISTED)
        }
        if (patch.any { (field, value) -> !storedEqual(after[field], value) }) stop(VaultProcedureException.Reason.NOT_PERSISTED)
    }

    private suspend fun freshRead(): AccountMetadata {
        val account = reader.readAccount()
        if (account.userId != userId) stop(VaultProcedureException.Reason.ACCOUNT_CHANGED)
        return account
    }

    companion object {
        private val VAULT_FIELDS = setOf("vault", "encryption_key_check", "encryption_key_check_iv", "encryption_key_check_version")

        /** The `vault` fields this build reads ([VaultMetadata], [RecoveryWrapMetadata]). */
        private val KNOWN_VAULT_FIELDS = setOf(
            "version", "wrapVersion", "kekSalt", "wrappedKey", "wrapIv",
            "keyCheck", "keyCheckIv", "keyCheckVersion", "migratedAt", "recoveryWrap",
        )

        private fun refuse(reason: MetadataStoreRefusal.Reason): Nothing = throw MetadataStoreRefusal(reason)

        private fun stop(reason: VaultProcedureException.Reason): Nothing = throw VaultProcedureException(reason)

        /**
         * Rule 5. The server replaces a top-level field whole, so the patch's vault must carry
         * every stored field this build does not know, and must leave alone a vault or
         * recovery wrap it cannot read. Then the recovery wrap and the counters.
         */
        private fun checkVault(patch: JsonObject, stored: JsonObject) {
            val next = patch["vault"] ?: return
            val nextVault = (VaultMetadata.read(next) as? VaultMetadata.Read.Valid)?.vault
            if (next !is JsonObject || nextVault == null) refuse(MetadataStoreRefusal.Reason.INCOMPLETE_VAULT)
            val old = stored["vault"]
            val oldVault = when (val read = VaultMetadata.read(old)) {
                is VaultMetadata.Read.Absent -> null
                is VaultMetadata.Read.Valid -> read.vault
                else -> stop(VaultProcedureException.Reason.UNREADABLE_STORED_VALUE)
            }
            checkRecoveryWrap(next["recoveryWrap"], (old as? JsonObject)?.get("recoveryWrap"))
            if (oldVault == null) return
            old as JsonObject
            if (nextVault.wrapVersion < oldVault.wrapVersion || nextVault.keyCheckVersion < oldVault.keyCheckVersion) {
                refuse(MetadataStoreRefusal.Reason.COUNTER_LOWERED)
            }
            if (old.any { (field, value) -> field !in KNOWN_VAULT_FIELDS && !storedEqual(next[field], value) }) {
                refuse(MetadataStoreRefusal.Reason.UNKNOWN_FIELD_DROPPED)
            }
        }

        /** Unchanged, or a valid wrap at the next version. The first is version 1. */
        private fun checkRecoveryWrap(next: JsonElement?, old: JsonElement?) {
            if (storedEqual(next, old)) return
            val oldVersion = when (val read = RecoveryWrapMetadata.read(old)) {
                is RecoveryWrapMetadata.Read.Absent -> 0
                is RecoveryWrapMetadata.Read.Valid -> read.recoveryWrap.recoveryVersion
                else -> stop(VaultProcedureException.Reason.UNREADABLE_STORED_VALUE)
            }
            val nextVersion = when (val read = RecoveryWrapMetadata.read(next)) {
                // Null and missing are both "none".
                is RecoveryWrapMetadata.Read.Absent -> if (oldVersion == 0) return else null
                is RecoveryWrapMetadata.Read.Valid -> read.recoveryWrap.recoveryVersion
                else -> null
            }
            if (nextVersion != oldVersion + 1) refuse(MetadataStoreRefusal.Reason.RECOVERY_WRAP_LOST)
        }

        /** Equal as stored: `1` and `1.0` are one number, and text matches character by character. */
        internal fun storedEqual(a: JsonElement?, b: JsonElement?): Boolean = when {
            a == null || b == null -> a == null && b == null
            a is JsonNull || b is JsonNull -> a is JsonNull && b is JsonNull
            a is JsonPrimitive && b is JsonPrimitive -> a.isString == b.isString && (a.content == b.content || (!a.isString && sameNumber(a, b)))
            a is JsonArray && b is JsonArray -> a.size == b.size && a.zip(b).all { (x, y) -> storedEqual(x, y) }
            a is JsonObject && b is JsonObject -> a.keys == b.keys && a.all { (field, value) -> storedEqual(value, b[field]) }
            else -> false
        }

        private fun sameNumber(a: JsonPrimitive, b: JsonPrimitive): Boolean {
            val x = a.content.toBigDecimalOrNull() ?: return false
            val y = b.content.toBigDecimalOrNull() ?: return false
            return x.compareTo(y) == 0
        }
    }
}
