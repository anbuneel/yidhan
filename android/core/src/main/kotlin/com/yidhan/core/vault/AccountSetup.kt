package com.yidhan.core.vault

import com.yidhan.core.crypto.Base64
import com.yidhan.core.crypto.KeyDerivation
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.MasterKey
import com.yidhan.core.crypto.PassphraseBytes
import com.yidhan.core.vault.VaultProcedureException.Reason
import java.nio.CharBuffer
import java.time.Clock
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/**
 * Setting up a new account straight into the wrapped vault, in one write
 * (`src/services/accountSetup.ts`).
 *
 * Whether it has a recovery key is settled in [prepare] and never changes. A passphrase the app
 * suggested goes without one. The reader's own always comes with one, and [commit] writes both.
 *
 * [prepare] makes `K`, wraps it under the passphrase and keeps everything in memory. Nothing
 * is written until [commit], which the caller runs once the writer has shown their copy: two of
 * the suggested words, or the recovery key, typed back.
 *
 * The keys are not handed out until [commit] has read its own write back. Call [discard] when
 * the setup is over, committed or not: it wipes the copy of `K` held here.
 */
class AccountSetup private constructor(
    private val userId: LowercaseUuid,
    /** Not private, so a test can show that [discard] wipes it. */
    internal val built: VaultBuilder.NewVault,
    /** Null for the whole life of a setup that goes without one. */
    private var recoveryKey: RecoveryKey?,
    private val clock: Clock,
    private val random: VaultRandom,
) : AutoCloseable {
    /** Guards the fields below. Held only between suspensions, never across one. */
    private val lock = Any()

    /** One commit at a time, so a second tap waits for the first instead of writing beside it. */
    private val commits = Mutex()

    private class Sent(val recoveryWrap: RecoveryWrapMetadata?)

    /**
     * What the last commit sent, so a write that landed and was reported as an error is
     * recognised on the retry.
     */
    private var sent: Sent? = null
    private var committed = false
    private var discarded = false

    /** A read showed exactly this setup on the server, whether or not [commit] then handed out the keys. */
    @Volatile
    var isStored = false
        private set

    /**
     * The recovery key, grouped, to show once. Nothing else keeps it. Empty when this setup has
     * none, once a [commit] has confirmed its write, and after [discard].
     */
    val recoveryKeyText: String get() = synchronized(lock) { recoveryKey?.text.orEmpty() }

    /**
     * True once a commit has sent its write, landed or not. From then on the server may hold
     * this setup, so the caller must not put it away to start another.
     */
    val hasSentWrite: Boolean get() = synchronized(lock) { sent != null }

    /**
     * Replaces the recovery key with a new one and returns its text. Refused once a write has
     * been sent: the server may hold the first key's wrap, so that write is retried, never
     * replaced.
     */
    fun newRecoveryKey(): String = synchronized(lock) {
        checkNotDiscarded()
        if (committed) throw VaultProcedureException(Reason.ALREADY_SET_UP)
        if (sent != null) throw VaultProcedureException(Reason.WRITE_ALREADY_SENT)
        val old = recoveryKey ?: throw VaultProcedureException(Reason.SET_UP_WITHOUT_RECOVERY_KEY)
        old.wipe()
        RecoveryKey.generate(random).also { recoveryKey = it }.text
    }

    /**
     * The write that sets the account up: `encryption_salt`, a retired legacy key check,
     * `encryption_version: 1` and the vault with any recovery wrap, together. Returns the
     * account's keys once a read-back shows exactly this setup stored. They are the caller's
     * own copy.
     *
     * Can be retried after a failure; the same wraps are written. Refuses when the account was
     * set up elsewhere meanwhile, or holds a vault of any kind.
     */
    suspend fun commit(store: AccountMetadataStore): MasterKey = commits.withLock {
        // Copies, taken before the first suspension: `discard` on another thread wipes the
        // originals.
        val (master, shownKey, ownKey) = synchronized(lock) {
            checkNotDiscarded()
            if (committed) return@withLock built.master.copy()
            Triple(built.master.copy(), recoveryKey, recoveryKey?.copy())
        }
        try {
            val before = store.readAccountOf(userId).metadata
            val landed = synchronized(lock) { sent }?.takeIf { holdsSetup(before, it) }
            // When it landed, only the last attempt's confirmation was lost.
            val written = landed ?: send(store, before, master, shownKey, ownKey)

            if (!holdsSetup(store.readAccountOf(userId).metadata, written)) throw VaultProcedureException(Reason.NOT_PERSISTED)
            isStored = true
            synchronized(lock) {
                // Put away while the write was in flight. The account is set up on the server;
                // the next sign-in unlocks it.
                checkNotDiscarded()
                committed = true
                // The writer has typed it back, and nothing uses it again.
                recoveryKey?.wipe()
                built.master.copy()
            }
        } finally {
            master.wipe()
            ownKey?.wipe()
        }
    }

    private suspend fun send(
        store: AccountMetadataStore,
        before: JsonObject,
        master: MasterKey,
        shownKey: RecoveryKey?,
        ownKey: RecoveryKey?,
    ): Sent {
        // Set up on another device since this screen opened. Never write over it: notes may
        // already be written under that key.
        if (before["encryption_salt"].isTruthy) throw VaultProcedureException(Reason.ALREADY_SET_UP)
        when (VaultMetadata.read(before["vault"])) {
            VaultMetadata.Read.Absent -> Unit
            is VaultMetadata.Read.Valid -> throw VaultProcedureException(Reason.ALREADY_SET_UP)
            VaultMetadata.Read.Unsupported, VaultMetadata.Read.Malformed ->
                throw VaultProcedureException(Reason.UNREADABLE_STORED_VALUE)
        }

        val sending = synchronized(lock) { sent }
            ?: Sent(ownKey?.let { RecoveryWrap.wrapChecked(master, it, userId, FIRST_RECOVERY_VERSION, clock, random) })
        synchronized(lock) {
            checkNotDiscarded()
            // The key on screen must be the key whose wrap is written.
            if (recoveryKey !== shownKey) throw VaultProcedureException(Reason.DISCARDED)
            sent = sending
        }
        store.writeMetadata(patch(sending.recoveryWrap))
        return sending
    }

    /**
     * Stops this setup and wipes its copy of `K` and the recovery key. A later [commit]
     * throws. A write already in flight may still land. Keys a [commit] already returned are
     * not touched.
     */
    fun discard(): Unit = synchronized(lock) {
        discarded = true
        built.master.wipe()
        recoveryKey?.wipe()
        Unit
    }

    override fun close() = discard()

    private fun checkNotDiscarded() {
        if (discarded) throw VaultProcedureException(Reason.DISCARDED)
    }

    /**
     * The one write. The vault key check travels with the vault and any recovery wrap with
     * both, so the account is never half set up. Without one the field is left out: null or an
     * empty object would read as damaged.
     */
    private fun patch(recoveryWrap: RecoveryWrapMetadata?) = JsonObject(
        built.retiredLegacyKeyCheck.jsonFields + mapOf(
            "encryption_salt" to JsonPrimitive(Base64.encode(built.legacySalt)),
            "encryption_version" to JsonPrimitive(1),
            "vault" to JsonObject(if (recoveryWrap == null) built.vault.jsonFields else built.vault.jsonFields.withRecoveryWrap(recoveryWrap)),
        ),
    )

    /**
     * Whether [metadata] holds exactly the setup this device wrote. When that had no recovery
     * wrap, one found there is another device's, made since. It is left alone.
     */
    private fun holdsSetup(metadata: JsonObject, written: Sent): Boolean {
        val stored = (VaultMetadata.read(metadata["vault"]) as? VaultMetadata.Read.Valid)?.vault ?: return false
        return metadata["encryption_salt"].stringValue == Base64.encode(built.legacySalt) &&
            stored.wrappedKey == built.vault.wrappedKey &&
            stored.keyCheck == built.vault.keyCheck &&
            (written.recoveryWrap == null || stored.recoveryWrap?.wrappedKey == written.recoveryWrap.wrappedKey)
    }

    companion object {
        /** The first recovery key an account has. */
        private const val FIRST_RECOVERY_VERSION = 1

        /**
         * Makes `K` and wraps it under [passphrase]. Runs Argon2id once, off the calling
         * thread. Throws [PassphrasePolicyException] for a passphrase that fails the policy.
         * [passphrase] is not changed; zeroing it is the caller's job.
         *
         * [suggested]: set up without a recovery key. Throws [Reason.NOT_SUGGESTED] unless
         * [passphrase] is one [PassphraseSuggestion] makes. The server cannot tell which it was, so
         * the refusal is here and not only on the screen.
         */
        suspend fun prepare(passphrase: CharArray, userId: LowercaseUuid, derivation: KeyDerivation, suggested: Boolean = false): AccountSetup =
            prepare(passphrase, userId, derivation, Clock.systemUTC(), VaultRandom.SYSTEM, suggested)

        internal suspend fun prepare(
            passphrase: CharArray,
            userId: LowercaseUuid,
            derivation: KeyDerivation,
            clock: Clock,
            random: VaultRandom,
            suggested: Boolean = false,
        ): AccountSetup {
            PassphrasePolicy.require(passphrase)
            if (suggested && !PassphraseSuggestion.isSuggestion(CharBuffer.wrap(passphrase))) throw VaultProcedureException(Reason.NOT_SUGGESTED)
            return PassphraseBytes(passphrase).use { bytes ->
                deriving {
                    // The web draws K, the salts and the IVs first, then the recovery key.
                    val built = VaultBuilder(derivation).newVault(bytes, userId, clock, random)
                    AccountSetup(userId, built, if (suggested) null else RecoveryKey.generate(random), clock, random)
                }
            }
        }
    }
}
