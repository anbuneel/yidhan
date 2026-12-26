package com.yidhan.core.vault

import com.yidhan.core.crypto.Base64
import com.yidhan.core.crypto.KeyDerivation
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.MasterKey
import com.yidhan.core.crypto.PassphraseBytes
import com.yidhan.core.vault.VaultProcedureException.Reason
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.JsonObject

/**
 * Unlocking with a recovery key (`recoveryUnlock` in `src/services/recoveryKit.ts`).
 *
 * This does not hand out keys. It returns a [PendingRecovery], and the only way from that to
 * the account's keys is [PendingRecovery.setPassphrase], after the new wrap is stored and read
 * back. No note is decrypted in between.
 */
class RecoveryUnlock internal constructor(private val derivation: KeyDerivation, private val random: VaultRandom) {
    constructor(derivation: KeyDerivation) : this(derivation, VaultRandom.SYSTEM)

    sealed interface Outcome {
        /** The key opened the vault and passed the vault key check. Set a new passphrase. */
        class Opened internal constructor(val pending: PendingRecovery) : Outcome

        /** Not a recovery key: the wrong length or characters. Nothing was read. */
        data object InvalidKey : Outcome

        /** A well-formed key that does not open this vault. */
        data object WrongKey : Outcome

        /** The account has no recovery key to open, or is not set up. */
        data object Unavailable : Outcome
    }

    /**
     * [cached] is the metadata this client already holds. The server's current vault is
     * preferred, because a key made on another device since sign-in is only there. The cached
     * vault is used when the server cannot be read or holds no valid vault. This does not write.
     */
    suspend fun unlock(recoveryKeyText: String, cached: AccountMetadata, reader: AccountMetadataReader): Outcome {
        val recoveryKey = RecoveryKey.parse(recoveryKeyText) ?: return Outcome.InvalidKey
        return recoveryKey.use {
            val storedSalt = cached.metadata["encryption_salt"]
            if (!storedSalt.isTruthy) return Outcome.Unavailable
            val legacySalt = storedSalt.stringValue?.let(Base64::decode)
                ?: throw PassphraseUnlockException(PassphraseUnlockException.Reason.INVALID_SALT)

            val vault = currentVault(cached, reader)
            if (vault?.recoveryWrap == null) return Outcome.Unavailable
            val master = VaultBuilder.openVault(recoveryKey, vault, cached.userId) ?: return Outcome.WrongKey
            Outcome.Opened(PendingRecovery(master, vault, cached.userId, legacySalt, VaultBuilder(derivation), random))
        }
    }

    private suspend fun currentVault(cached: AccountMetadata, reader: AccountMetadataReader): VaultMetadata? = try {
        FreshVault.read(reader, cached.userId).vault
    } catch (error: Exception) {
        // A cancelled caller is not an unreachable server.
        currentCoroutineContext().ensureActive()
        if (error is VaultProcedureException && error.reason == Reason.ACCOUNT_CHANGED) throw error
        (VaultMetadata.read(cached.metadata["vault"]) as? VaultMetadata.Read.Valid)?.vault
    }
}

/**
 * Keys opened with a recovery key and held back until a new passphrase is saved
 * (`RecoveryReset` on the web). Nothing outside this module can read a note with them until
 * [setPassphrase] returns them.
 *
 * Call [discard] when the recovery is over, finished or not.
 */
class PendingRecovery internal constructor(
    /** Not private, so a test can show that [discard] wipes it. */
    internal val master: MasterKey,
    /** The vault the next write is computed from. */
    private var base: VaultMetadata,
    private val userId: LowercaseUuid,
    private val legacySalt: ByteArray,
    private val builder: VaultBuilder,
    private val random: VaultRandom,
) : AutoCloseable {
    /** Guards [discarded] and [master]. Held only between suspensions, never across one. */
    private val lock = Any()

    /** One attempt at a time. Guards [base] and [ownWraps]. */
    private val attempts = Mutex()

    /**
     * Passphrase wraps this recovery wrote, so a write that landed and was reported as an error
     * is recognised on the retry.
     */
    private val ownWraps = mutableSetOf<String>()
    private var discarded = false

    /**
     * Re-wraps `K` under a new passphrase (design §2.1) and returns the account's keys once the
     * server holds the new wrap. They are the caller's own copy.
     *
     * One write: the new wrap, `wrapVersion` and `keyCheckVersion` each up by one, the stored
     * recovery wrap carried over untouched, and the legacy key check retired. Stops with
     * [Reason.CHANGED_ELSEWHERE] when another device changed the passphrase; the caller then
     * drops this recovery and asks for an unlock again.
     *
     * Throws [PassphrasePolicyException] for a passphrase that fails the policy. Runs Argon2id
     * once, or twice on a retry after a write that landed unconfirmed. [passphrase] is not
     * changed; zeroing it is the caller's job.
     */
    suspend fun setPassphrase(passphrase: CharArray, store: AccountMetadataStore): MasterKey {
        PassphrasePolicy.require(passphrase)
        return PassphraseBytes(passphrase).use { bytes ->
            attempts.withLock {
                // A copy, taken before the first suspension: `discard` on another thread wipes
                // the original.
                copyOfKeys().use { own -> rewrap(bytes, own, store) }
                copyOfKeys()
            }
        }
    }

    private suspend fun rewrap(passphrase: PassphraseBytes, own: MasterKey, store: AccountMetadataStore) {
        // Read before deriving, so another device's change is caught before Argon2id.
        val first = FreshVault.read(store, userId).vault
        checkNotDiscarded()
        if (first.wrappedKey != base.wrappedKey) {
            if (first.wrappedKey !in ownWraps) throw VaultProcedureException(Reason.CHANGED_ELSEWHERE)
            base = first
            // An earlier write of ours landed and only its confirmation was lost. If this
            // passphrase opens it, the work is done: do not wrap a second time.
            if (deriving { builder.unlockVault(passphrase, first, userId)?.use { it.sameKeyAs(own) } ?: false }) return
        }

        val rewrapped = deriving { builder.rewrappedVault(passphrase, own, base, legacySalt, userId, random) }

        // Read again as late as possible: Argon2id ran above, and the write follows.
        val fresh = FreshVault.read(store, userId)
        if (fresh.vault.wrappedKey != base.wrappedKey) throw VaultProcedureException(Reason.CHANGED_ELSEWHERE)
        checkNotDiscarded()

        ownWraps += rewrapped.vault.wrappedKey
        store.writeMetadata(patch(fresh.raw, rewrapped))

        val after = FreshVault.read(store, userId).vault
        if (after.wrappedKey != rewrapped.vault.wrappedKey) throw VaultProcedureException(Reason.NOT_PERSISTED)
        base = after
    }

    /**
     * Closes this recovery and wipes its copy of `K`. A later [setPassphrase] throws and
     * returns no keys. Keys it already returned are not touched.
     */
    fun discard() = synchronized(lock) {
        discarded = true
        master.wipe()
    }

    override fun close() = discard()

    /** Throws when this recovery was closed, also while a write was in flight. */
    private fun copyOfKeys(): MasterKey = synchronized(lock) {
        checkNotDiscarded()
        master.copy()
    }

    private fun checkNotDiscarded() = synchronized(lock) {
        if (discarded) throw VaultProcedureException(Reason.DISCARDED)
    }

    private companion object {
        /**
         * `{ vault: { ...raw, ...next }, ...retiredLegacyKeyCheck }`. `next` has no
         * `recoveryWrap`, so the stored one stays exactly as it is, and so does every field
         * this build does not know.
         */
        fun patch(raw: JsonObject, rewrapped: VaultBuilder.Rewrapped) = JsonObject(
            rewrapped.retiredLegacyKeyCheck.jsonFields + ("vault" to JsonObject(raw + rewrapped.vault.jsonFields)),
        )
    }
}
