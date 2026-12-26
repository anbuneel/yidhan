package com.yidhan.core.vault

import com.yidhan.core.crypto.KeyCheckFormat
import com.yidhan.core.crypto.KeyDerivation
import com.yidhan.core.crypto.KeyWipedException
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.MasterKey
import com.yidhan.core.crypto.PassphraseBytes
import java.time.Clock
import kotlinx.serialization.json.JsonObject

/**
 * Migrating an account that has no vault: wrap its existing `K` under a KEK from the
 * passphrase and store it as `user_metadata.vault` (`migrateToWrappedKey` in
 * `src/services/vaultUnlock.ts`, design §3.1).
 *
 * This writes. It is never called from an unlock: the caller chooses to run it, with the
 * ticket a legacy unlock returned.
 */
class VaultMigration internal constructor(derivation: KeyDerivation, private val clock: Clock, private val random: VaultRandom) {
    constructor(derivation: KeyDerivation) : this(derivation, Clock.systemUTC(), VaultRandom.SYSTEM)

    private val builder = VaultBuilder(derivation)

    /**
     * Everything a migration needs. Only a legacy unlock of an account with no vault makes one.
     * [migrate] leaves it intact for a retry, so [wipe] it when done.
     */
    class Ticket internal constructor(
        internal val userId: LowercaseUuid,
        internal val master: MasterKey,
        /**
         * The passphrase that unlock verified. The new vault opens with it and nothing else, so
         * a caller cannot name another one.
         */
        internal val passphrase: PassphraseBytes,
        internal val legacySalt: ByteArray,
        /** The legacy key check the unlock verified. `K` must still open it before it is wrapped. */
        internal val legacyKeyCheck: LegacyKeyCheckFields,
    ) : AutoCloseable {
        /** Zeroes this copy of `K` and the passphrase. [migrate] then throws [KeyWipedException] and writes nothing. */
        fun wipe() {
            master.wipe()
            passphrase.wipe()
        }

        override fun close() = wipe()
    }

    enum class Outcome {
        /** A complete vault was written and read back. */
        MIGRATED,

        /**
         * A vault was already stored, in any form. Nothing was written. A vault this build
         * cannot read counts: it is not replaced.
         */
        VAULT_ALREADY_PRESENT,

        /** Another account is signed in now. Nothing was written. */
        ACCOUNT_CHANGED,
    }

    /**
     * One write that carries the whole vault, so an interruption leaves either no vault or a
     * complete one. The legacy fields are not touched. Runs Argon2id once.
     */
    suspend fun migrate(ticket: Ticket, store: AccountMetadataStore): Outcome {
        if (ticket.master.isWiped) throw KeyWipedException()
        val vault = deriving {
            builder.migratedVault(ticket.passphrase, ticket.master, ticket.legacySalt, ticket.userId, ticket.legacyKeyCheck, clock, random)
        }

        // The session may have changed while Argon2id ran. A vault written into another
        // account would not unwrap there, because the AAD binds the user id.
        val current = store.readAccount()
        // A lock while the read was in flight wipes the ticket. Stop before writing.
        if (ticket.master.isWiped) throw KeyWipedException()
        if (current.userId != ticket.userId) return Outcome.ACCOUNT_CHANGED
        // Another device may have migrated meanwhile. Anything but absent stops here.
        if (VaultMetadata.read(current.metadata["vault"]) != VaultMetadata.Read.Absent) return Outcome.VAULT_ALREADY_PRESENT

        store.writeMetadata(JsonObject(mapOf("vault" to JsonObject(vault.jsonFields))))

        // Done when a complete vault reads back.
        if (VaultMetadata.read(store.readAccount().metadata["vault"]) !is VaultMetadata.Read.Valid) {
            throw VaultProcedureException(VaultProcedureException.Reason.NOT_PERSISTED)
        }
        return Outcome.MIGRATED
    }
}

/**
 * Rewriting a v1-format legacy key check in the current format (`upgradeLegacyKeyCheck` in
 * `src/services/vaultUnlock.ts`). This writes. It is never called from an unlock.
 */
object LegacyKeyCheckUpgrade {
    /** Only a legacy unlock that verified a v1 key check makes one. [wipe] it when done. */
    class Ticket internal constructor(
        internal val userId: LowercaseUuid,
        internal val keys: MasterKey,
        /** The stored key check the unlock verified. */
        internal val verified: LegacyKeyCheckFields,
    ) : AutoCloseable {
        /** Zeroes this copy of `K`. [upgrade] then throws [KeyWipedException] and writes nothing. */
        fun wipe() = keys.wipe()

        override fun close() = wipe()
    }

    enum class Outcome {
        UPGRADED,

        /** Another account is signed in now. Nothing was written. */
        ACCOUNT_CHANGED,

        /** The stored key check is no longer the one the unlock verified. Nothing was written. */
        KEY_CHECK_CHANGED,
    }

    /**
     * Writes the three legacy key-check fields and nothing else.
     *
     * The web writes without reading first. This reads fresh and stops if the stored key check
     * changed since the unlock: a passphrase change on another device retires the legacy key
     * check, and writing a working one back over it would let the old passphrase unlock again
     * through the legacy fallback.
     */
    suspend fun upgrade(ticket: Ticket, store: AccountMetadataStore): Outcome = upgrade(ticket, store, VaultRandom.SYSTEM)

    internal suspend fun upgrade(ticket: Ticket, store: AccountMetadataStore, random: VaultRandom): Outcome {
        if (ticket.keys.isWiped) throw KeyWipedException()
        val current = store.readAccount()
        if (current.userId != ticket.userId) return Outcome.ACCOUNT_CHANGED
        val stored = current.metadata
        val unchanged = stored["encryption_key_check"].stringValue == ticket.verified.keyCheck &&
            stored["encryption_key_check_iv"].stringValue == ticket.verified.keyCheckIv &&
            KeyCheckFormat.ofLegacyKeyCheck(stored["encryption_key_check_version"]) == ticket.verified.format
        if (!unchanged) return Outcome.KEY_CHECK_CHANGED

        // Throws when a lock wiped the ticket while the read was in flight.
        val upgraded = LegacyKeyCheckFields(VaultBuilder.keyCheckUnder(ticket.keys, ticket.userId, random))
        store.writeMetadata(JsonObject(upgraded.jsonFields))
        return Outcome.UPGRADED
    }
}
