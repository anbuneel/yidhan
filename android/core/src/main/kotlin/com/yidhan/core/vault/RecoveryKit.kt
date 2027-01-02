package com.yidhan.core.vault

import com.yidhan.core.crypto.KeyWipedException
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.MasterKey
import com.yidhan.core.sync.ClientVersionGate
import com.yidhan.core.vault.VaultProcedureException.Reason
import java.time.Clock
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.JsonObject

/**
 * Making a recovery key for an unlocked account and storing `wrap(RK, K)` as
 * `vault.recoveryWrap` (`prepareRecoveryKit` in `src/services/recoveryKit.ts`).
 *
 * Each write is preceded by a fresh read and followed by a read-back. A write by another device in
 * between is caught by the store: nothing is written over it.
 *
 * Call [discard] when the screen closes. A saved kit has already wiped its keys.
 */
class RecoveryKit private constructor(
    private val userId: LowercaseUuid,
    /** Not private, so a test can show that [discard] wipes it. */
    internal val master: MasterKey,
    internal val recoveryKey: RecoveryKey,
    /** The stored wrap this kit replaces, or null. Checked again at commit. */
    private val expected: String?,
    private val clientVersionGate: ClientVersionGate?,
    private val clock: Clock,
    private val random: VaultRandom,
) : AutoCloseable {
    /** The recovery key, grouped, to show once. Nothing else keeps it. */
    val recoveryKeyText: String = recoveryKey.text

    /** Guards the fields below. Held only between suspensions, never across one. */
    private val lock = Any()

    /** One commit at a time, so a second tap waits for the first instead of writing beside it. */
    private val commits = Mutex()

    /**
     * Every wrap this kit sent, so a write that landed and was reported as an error is
     * recognised on the retry. All of them hold the key on screen.
     */
    private val sent = mutableSetOf<String>()
    private var saved = false
    private var discarded = false

    /**
     * Stores the wrap. Returns only once a read-back shows it on the server. Can be retried
     * after a failure; the same key is written, and a write that already landed is not sent
     * again.
     */
    suspend fun commit(store: AccountMetadataStore): Unit = commits.withLock {
        if (clientVersionGate?.blocksSends == true) throw VaultProcedureException(Reason.CLIENT_OUTDATED)
        // Copies, taken before the first suspension: `discard` on another thread wipes the
        // originals.
        val (ownMaster, ownKey) = synchronized(lock) {
            if (saved) return@withLock
            checkNotDiscarded()
            master.copy() to recoveryKey.copy()
        }
        try {
            save(store, ownMaster, ownKey)
        } finally {
            ownMaster.wipe()
            ownKey.wipe()
        }
    }

    private suspend fun save(store: AccountMetadataStore, ownMaster: MasterKey, ownKey: RecoveryKey) {
        val fresh = FreshVault.read(store, userId)
        val current = fresh.vault.recoveryWrap?.wrappedKey
        // The last attempt landed and only its confirmation was lost.
        if (isOwn(current)) return finish()

        when (RecoveryWrapMetadata.read(fresh.raw["recoveryWrap"])) {
            RecoveryWrapMetadata.Read.Absent, is RecoveryWrapMetadata.Read.Valid -> Unit
            RecoveryWrapMetadata.Read.Unsupported, RecoveryWrapMetadata.Read.Malformed ->
                throw VaultProcedureException(Reason.UNREADABLE_STORED_VALUE)
        }
        // The recovery key, or the vault key, changed on another device.
        if (current != expected || !VaultBuilder.opensKeyCheck(ownMaster, fresh.vault, userId)) {
            throw VaultProcedureException(Reason.CHANGED_ELSEWHERE)
        }

        val recoveryVersion = (fresh.vault.recoveryWrap?.recoveryVersion ?: 0) + 1
        val recoveryWrap = RecoveryWrap.wrapChecked(ownMaster, ownKey, userId, recoveryVersion, clock, random)
        synchronized(lock) {
            checkNotDiscarded()
            sent += recoveryWrap.wrappedKey
        }
        try {
            store.writeMetadata(JsonObject(mapOf("vault" to JsonObject(fresh.raw.withRecoveryWrap(recoveryWrap)))))
        } catch (error: VaultProcedureException) {
            // Another write came first. It may be this kit's own earlier one, landing late.
            if (error.reason != Reason.CHANGED_ELSEWHERE || !isOwn(FreshVault.read(store, userId).vault.recoveryWrap?.wrappedKey)) throw error
            return finish()
        }

        if (!isOwn(FreshVault.read(store, userId).vault.recoveryWrap?.wrappedKey)) {
            throw VaultProcedureException(Reason.NOT_PERSISTED)
        }
        finish()
    }

    private fun isOwn(wrappedKey: String?) = synchronized(lock) { wrappedKey in sent }

    /** Nothing uses the keys again, so they are wiped. */
    private fun finish() = synchronized(lock) {
        saved = true
        discard()
    }

    /**
     * Stops this kit and wipes its copy of `K` and the recovery key. A later [commit] throws,
     * unless the key was already saved. [recoveryKeyText] is a `String` and keeps its text.
     */
    fun discard() = synchronized(lock) {
        discarded = true
        master.wipe()
        recoveryKey.wipe()
    }

    override fun close() = discard()

    private fun checkNotDiscarded() {
        if (discarded) throw VaultProcedureException(Reason.DISCARDED)
    }

    companion object {
        /**
         * Refuses up front, before any key is shown, when the account has no usable vault, when
         * [keys] do not open it, when the stored recovery wrap is one this build cannot read,
         * or when a recovery key exists and [replaceExisting] is false: a device with stale
         * metadata must not silently replace a key made elsewhere.
         *
         * An account that has just migrated has its vault only once the migration lands. Wait
         * for [VaultMigration.migrate] before calling this.
         */
        suspend fun prepare(
            keys: MasterKey,
            userId: LowercaseUuid,
            reader: AccountMetadataReader,
            replaceExisting: Boolean = false,
            clientVersionGate: ClientVersionGate? = null,
        ): RecoveryKit = prepare(keys, userId, reader, replaceExisting, Clock.systemUTC(), VaultRandom.SYSTEM, clientVersionGate)

        internal suspend fun prepare(
            keys: MasterKey,
            userId: LowercaseUuid,
            reader: AccountMetadataReader,
            replaceExisting: Boolean,
            clock: Clock,
            random: VaultRandom,
            clientVersionGate: ClientVersionGate? = null,
        ): RecoveryKit {
            if (clientVersionGate?.blocksSends == true) throw VaultProcedureException(Reason.CLIENT_OUTDATED)
            if (keys.isWiped) throw KeyWipedException()
            val fresh = FreshVault.read(reader, userId)
            // Its own copy: `discard` wipes it, and must not wipe the caller's key. Throws when
            // a lock wiped the caller's keys while the read was in flight.
            val master = keys.copy()
            try {
                if (!VaultBuilder.opensKeyCheck(master, fresh.vault, userId)) throw VaultProcedureException(Reason.KEYS_DO_NOT_VERIFY)
                val expected = when (val existing = RecoveryWrapMetadata.read(fresh.raw["recoveryWrap"])) {
                    RecoveryWrapMetadata.Read.Absent -> null
                    is RecoveryWrapMetadata.Read.Valid ->
                        if (replaceExisting) existing.recoveryWrap.wrappedKey else throw VaultProcedureException(Reason.RECOVERY_KEY_EXISTS)
                    // Do not write over what this build cannot read.
                    RecoveryWrapMetadata.Read.Unsupported, RecoveryWrapMetadata.Read.Malformed ->
                        throw VaultProcedureException(Reason.UNREADABLE_STORED_VALUE)
                }
                return RecoveryKit(userId, master, RecoveryKey.generate(random), expected, clientVersionGate, clock, random)
            } catch (error: Throwable) {
                master.wipe()
                throw error
            }
        }
    }
}
