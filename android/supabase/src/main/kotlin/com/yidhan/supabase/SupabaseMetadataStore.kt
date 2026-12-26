package com.yidhan.supabase

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.session.AuthGatewayException
import com.yidhan.core.vault.AccountMetadata
import com.yidhan.core.vault.AccountMetadataReader
import com.yidhan.core.vault.AccountMetadataStore
import com.yidhan.core.vault.MovedMarker
import com.yidhan.core.vault.RecoveryWrapMetadata
import com.yidhan.core.vault.VaultMetadata
import com.yidhan.core.vault.VaultProcedureException
import io.ktor.http.HttpMethod
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.longOrNull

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

/** One read of the account's row in `account_vaults`. */
internal class VaultRead(
    val account: AccountMetadata,
    /** Every write names the revision it read. Null when there is no row: the account is not set up. */
    val revision: Long?,
)

/**
 * Reads the account's row. The first contact after an unlock without a connection waits for this read,
 * so both its requests go around the gate ([AuthSessions.sendAtOnce]).
 *
 * "Not set up" is only ever the server's answer: no row, and nothing in `user_metadata` that says the
 * account has a key. Everything else throws.
 */
internal class SupabaseMetadataReader(private val api: AuthApi, private val sessions: AuthSessions) : AccountMetadataReader {
    override suspend fun readAccount(): AccountMetadata = read().account

    suspend fun read(): VaultRead {
        val userId = (sessions.current() ?: throw sessionRejected()).userId
        // PostgREST says 401 for a bad token. Its 403 is about the table.
        val reply = sessions.sendAtOnce(userId, isRefused = { it.status == 401 }) { api.table(it, "$VAULTS?select=$ROW&user_id=eq.$userId") }
        reply.vaultRow()?.let { return it }
        // The table shows no row for a new account, and for one that an app from before the table set up.
        // Only the auth server can tell them apart.
        val user = sessions.sendAtOnce(userId) { api.user(it) }.account()
        if (user.userId != userId) throw VaultProcedureException(VaultProcedureException.Reason.ACCOUNT_CHANGED)
        if (MovedMarker.saysSetUp(user.metadata)) throw AuthGatewayException(AuthGatewayException.Reason.KEY_NOT_IN_TABLE)
        return VaultRead(AccountMetadata(userId, JsonObject(emptyMap())), revision = null)
    }
}

/** The row in a reply, or null when it holds none. A row without a salt or a revision is an error, and never a new account. */
private fun AuthReply.vaultRow(): VaultRead? {
    val row = rows().firstOrNull() ?: return null
    val userId = row["user_id"].text?.let(LowercaseUuid::parse)
    val data = row["data"] as? JsonObject
    val revision = (row["revision"] as? JsonPrimitive)?.takeUnless { it.isString }?.longOrNull
    val salt = data?.get("encryption_salt").text
    if (userId == null || data == null || revision == null || salt.isNullOrEmpty() || salt == MovedMarker.SALT) throw serverError()
    return VaultRead(AccountMetadata(userId, data), revision)
}

private const val VAULTS = "account_vaults"
private const val ROW = "user_id,data,revision"

/**
 * [AccountMetadataStore] over the account's row in `account_vaults`
 * (`supabase/migrations/add_account_vaults.sql`).
 *
 * An update names the revision it read, so the database changes nothing when another device wrote
 * first. A setup is an insert, and the table takes one row for each account. **Never an upsert, and never
 * a blind retry:** either would write over the other device.
 *
 * The vault procedures in `core` already read fresh, compare and read back. This store checks their
 * rules again before it sends, so a bug in a procedure cannot reach the server (`client-contract.md`,
 * "Metadata writes"):
 *
 * 1. One read allows one write.
 * 2. Write only the fields the procedure names, and send the rest of the row as it was read.
 * 3. Never write over a value this build cannot read, and keep every field it does not know.
 * 4. When no row changed, read again: it is this device's own write, which landed and lost its answer,
 *    or another device's.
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
    private val reader: SupabaseMetadataReader,
    private val userId: LowercaseUuid,
    private val purpose: Purpose,
    private val mayWrite: suspend () -> Boolean,
) : AccountMetadataStore {
    enum class Purpose(val fields: Set<String>) {
        /** The migration, the key-check upgrade, the re-wrap and a recovery key. */
        VAULT(VAULT_FIELDS),

        /** New account setup. */
        SETUP(VAULT_FIELDS + setOf("encryption_salt", "encryption_version")),
    }

    /** What the procedure decided from: its last read. */
    @Volatile
    private var decidedFrom: VaultRead? = null

    override suspend fun readAccount(): AccountMetadata = freshRead().also { decidedFrom = it }.account

    override suspend fun writeMetadata(patch: JsonObject) {
        if (patch.isEmpty() || !purpose.fields.containsAll(patch.keys)) refuse(MetadataStoreRefusal.Reason.FIELD_NOT_WRITABLE)
        val base = decidedFrom ?: refuse(MetadataStoreRefusal.Reason.NO_READ_BEFORE_WRITE)
        decidedFrom = null
        if (purpose == Purpose.SETUP && base.revision != null) stop(VaultProcedureException.Reason.ALREADY_SET_UP)
        if (purpose == Purpose.VAULT && base.revision == null) stop(VaultProcedureException.Reason.NOT_READY)
        checkVault(patch, base.account.metadata)

        // The token decides which account the server writes to.
        val session = sessions.live(userId)
        // A lock or a sign-out since the procedure started. Nothing waits between this and
        // sending.
        currentCoroutineContext().ensureActive()
        if (!mayWrite()) stop(VaultProcedureException.Reason.DISCARDED)
        val stored = confirming { send(session.accessToken, JsonObject(base.account.metadata + patch), base.revision) ?: freshRead() }
        if (patch.all { (field, value) -> storedEqual(stored.account.metadata[field], value) }) return
        stop(
            when {
                stored.revision == null -> VaultProcedureException.Reason.NOT_PERSISTED
                // Another device's row, and nothing was written over it.
                purpose == Purpose.SETUP -> VaultProcedureException.Reason.ALREADY_SET_UP
                else -> VaultProcedureException.Reason.CHANGED_ELSEWHERE
            },
        )
    }

    /** The row as written, or null when none was. */
    private suspend fun send(accessToken: String, data: JsonObject, revision: Long?): VaultRead? {
        val reply = if (revision == null) {
            // `user_id` is the column's default, the token's account: a client may not send it.
            api.write(accessToken, HttpMethod.Post, "$VAULTS?select=$ROW", JsonObject(mapOf("data" to data)))
        } else {
            val body = JsonObject(mapOf("data" to data, "revision" to JsonPrimitive(revision + 1)))
            api.write(accessToken, HttpMethod.Patch, "$VAULTS?user_id=eq.$userId&revision=eq.$revision&select=$ROW", body)
        }
        if (revision == null && reply.errorCode in HAS_A_KEY) return null
        if (!reply.isSuccess) throw Refused()
        return reply.vaultRow()
    }

    /** The server answered the write with an error. */
    private class Refused : Exception()

    /**
     * Runs [body], which sends the write. The server may have it and only the answer was lost, so a
     * failure after that is not "nothing changed". A retry reads fresh and recognises a write that landed.
     */
    private suspend fun confirming(body: suspend () -> VaultRead): VaultRead = try {
        body()
    } catch (_: Refused) {
        throw serverError()
    } catch (error: AuthGatewayException) {
        when (error.reason) {
            AuthGatewayException.Reason.SESSION_REJECTED, AuthGatewayException.Reason.KEY_NOT_IN_TABLE -> throw error
            else -> stop(VaultProcedureException.Reason.NOT_PERSISTED)
        }
    }

    private suspend fun freshRead(): VaultRead {
        val read = reader.read()
        if (read.account.userId != userId) stop(VaultProcedureException.Reason.ACCOUNT_CHANGED)
        return read
    }

    companion object {
        /** A row is there already, or `user_metadata` says that the account has a key. */
        private val HAS_A_KEY = setOf("23505", "23514")

        private val VAULT_FIELDS = setOf("vault", "encryption_key_check", "encryption_key_check_iv", "encryption_key_check_version")

        /** The `vault` fields this build reads ([VaultMetadata], [RecoveryWrapMetadata]). */
        private val KNOWN_VAULT_FIELDS = setOf(
            "version", "wrapVersion", "kekSalt", "wrappedKey", "wrapIv",
            "keyCheck", "keyCheckIv", "keyCheckVersion", "migratedAt", "recoveryWrap",
        )

        private fun refuse(reason: MetadataStoreRefusal.Reason): Nothing = throw MetadataStoreRefusal(reason)

        private fun stop(reason: VaultProcedureException.Reason): Nothing = throw VaultProcedureException(reason)

        /**
         * Rule 3. The write replaces a top-level field whole, so the patch's vault must carry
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
