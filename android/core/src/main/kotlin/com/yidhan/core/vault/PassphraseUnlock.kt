package com.yidhan.core.vault

import com.yidhan.core.crypto.Argon2id
import com.yidhan.core.crypto.Base64
import com.yidhan.core.crypto.KeyCheck
import com.yidhan.core.crypto.KeyCheckFormat
import com.yidhan.core.crypto.KeyDerivation
import com.yidhan.core.crypto.MasterKey
import com.yidhan.core.crypto.PassphraseBytes
import kotlinx.serialization.json.JsonObject

/** The account cannot be unlocked with any passphrase as its metadata stands. */
class PassphraseUnlockException(val reason: Reason) : Exception(reason.name) {
    enum class Reason {
        /** No `encryption_salt`: encryption was never set up for this account. */
        NOT_SET_UP,

        /** `encryption_salt` is not base64, or is not 16 bytes where the legacy derivation needs it. */
        INVALID_SALT,

        /** No usable vault, and the legacy key check is missing. */
        INCOMPLETE_KEY_CHECK,

        /** No usable vault, and `encryption_key_check_version` is one this build does not know. */
        UNSUPPORTED_KEY_CHECK_FORMAT,
    }
}

/**
 * Unlock with a passphrase (`passphraseUnlock` in `src/services/vaultUnlock.ts`).
 *
 * **This never writes.** It takes metadata, or a reader that can only read. The web starts a
 * migration and a key-check upgrade from inside its unlock; here those are separate
 * procedures ([VaultMigration], [LegacyKeyCheckUpgrade]) that need a store and a ticket from
 * [FollowUp].
 *
 * Runs Argon2id once, or twice when a vault is present and does not open, off the calling
 * thread. An [com.yidhan.core.crypto.Argon2Exception] is not a wrong passphrase.
 */
class PassphraseUnlock(private val derivation: KeyDerivation) {
    private val builder = VaultBuilder(derivation)

    /** How the keys were reached. */
    enum class Path {
        /** The vault opened. */
        VAULT,

        /** No usable vault; the legacy derivation verified. */
        LEGACY,

        /**
         * A valid vault did not open with this passphrase, and the legacy derivation
         * verified. The vault is damaged or out of step. It is left alone.
         */
        LEGACY_FALLBACK,
    }

    /** Closing it wipes any keys it holds. */
    sealed interface Outcome : AutoCloseable

    /** The caller owns [keys] and [followUp]: wipe both, the tickets as soon as they are used. */
    class Unlocked internal constructor(
        /** The account's keys. They have passed a key check. */
        val keys: MasterKey,
        val path: Path,
        /** What a caller that is allowed to write could do next. */
        val followUp: FollowUp,
    ) : Outcome {
        override fun close() {
            keys.wipe()
            followUp.wipe()
        }
    }

    /**
     * Nothing unlocked. Also the answer when a vault is present, did not open, and the legacy
     * fields are missing, unknown or retired.
     */
    data object WrongPassphrase : Outcome {
        override fun close() = Unit
    }

    /**
     * Each ticket holds its own copy of `K`, and the migration's the passphrase too. Nothing wipes a ticket that is dropped, so a
     * caller that does not use them must call [wipe].
     */
    class FollowUp internal constructor(
        /**
         * Set when the account has no vault at all. Null when a vault exists in any form, a
         * broken one included, so a vault this build cannot read is never replaced.
         */
        val migration: VaultMigration.Ticket? = null,
        /** Set when the legacy key check verified in the old v1 format. */
        val legacyKeyCheckUpgrade: LegacyKeyCheckUpgrade.Ticket? = null,
        /**
         * Offer a recovery key: the vault opened and holds no recovery wrap, or the account
         * is about to migrate. Never when a recovery wrap exists in any form.
         */
        val offerRecoveryKey: Boolean = false,
    ) {
        fun wipe() {
            migration?.wipe()
            legacyKeyCheckUpgrade?.wipe()
        }
    }

    /** Reads the account, then unlocks. The reader cannot write. */
    suspend fun unlock(passphrase: CharArray, reader: AccountMetadataReader): Outcome =
        PassphraseBytes(passphrase).use { bytes ->
            val account = reader.readAccount()
            deriving { unlockNow(bytes, account) }
        }

    /**
     * Unlocks from metadata the caller already holds. [passphrase] is read before this first
     * suspends and is not changed; zeroing it is the caller's job.
     */
    suspend fun unlock(passphrase: CharArray, account: AccountMetadata): Outcome =
        PassphraseBytes(passphrase).use { bytes -> deriving { unlockNow(bytes, account) } }

    /** Design §3.3: the wrapped key first, then the legacy derivation. */
    private fun unlockNow(passphrase: PassphraseBytes, account: AccountMetadata): Outcome {
        val storedSalt = account.metadata["encryption_salt"]
        if (!storedSalt.isTruthy) throw PassphraseUnlockException(PassphraseUnlockException.Reason.NOT_SET_UP)
        val salt = storedSalt.stringValue?.let(Base64::decode)
            ?: throw PassphraseUnlockException(PassphraseUnlockException.Reason.INVALID_SALT)
        val storedVault = account.metadata["vault"]
        val vaultRead = VaultMetadata.read(storedVault)

        if (vaultRead is VaultMetadata.Read.Valid) {
            builder.unlockVault(passphrase, vaultRead.vault, account.userId)?.let { keys ->
                val recovery = RecoveryWrapMetadata.read((storedVault as JsonObject)["recoveryWrap"])
                return Unlocked(keys, Path.VAULT, FollowUp(offerRecoveryKey = recovery is RecoveryWrapMetadata.Read.Absent))
            }
            // A wrong passphrase, or a vault that does not open. The legacy fields still
            // describe the same K unless the passphrase was changed, so try them before
            // answering: a broken vault must not lock the reader out. The vault is never
            // written over, and no migration is offered.
            val legacy = unlockWithLegacyKeys(passphrase, salt, account, onlyPath = false) ?: return WrongPassphrase
            return Unlocked(legacy.keys, Path.LEGACY_FALLBACK, FollowUp(legacyKeyCheckUpgrade = legacy.upgradeTicket(account)))
        }

        val legacy = unlockWithLegacyKeys(passphrase, salt, account, onlyPath = true) ?: return WrongPassphrase
        // Only an absent vault migrates. An unsupported or malformed one stays as it is.
        val absent = vaultRead is VaultMetadata.Read.Absent
        return Unlocked(
            legacy.keys,
            Path.LEGACY,
            FollowUp(
                migration = if (absent) {
                    VaultMigration.Ticket(account.userId, legacy.keys.copy(), passphrase.copy(), salt, legacy.keyCheck)
                } else {
                    null
                },
                legacyKeyCheckUpgrade = legacy.upgradeTicket(account),
                offerRecoveryKey = absent,
            ),
        )
    }

    private class LegacyUnlock(val keys: MasterKey, val keyCheck: LegacyKeyCheckFields) {
        fun upgradeTicket(account: AccountMetadata): LegacyKeyCheckUpgrade.Ticket? =
            if (keyCheck.format == KeyCheckFormat.CURRENT) null else LegacyKeyCheckUpgrade.Ticket(account.userId, keys.copy(), keyCheck)
    }

    /**
     * Derives from `encryption_salt` and verifies `encryption_key_check`
     * (`unlockWithLegacyKeys`). Null for a wrong passphrase.
     *
     * With [onlyPath], missing or unknown key-check metadata throws: "wrong passphrase" would
     * be false, since none is right.
     */
    private fun unlockWithLegacyKeys(
        passphrase: PassphraseBytes,
        salt: ByteArray,
        account: AccountMetadata,
        onlyPath: Boolean,
    ): LegacyUnlock? {
        fun refuse(reason: PassphraseUnlockException.Reason): LegacyUnlock? =
            if (onlyPath) throw PassphraseUnlockException(reason) else null

        val metadata = account.metadata
        val keyCheck = metadata["encryption_key_check"].stringValue
        val keyCheckIv = metadata["encryption_key_check_iv"].stringValue
        if (keyCheck.isNullOrEmpty() || keyCheckIv.isNullOrEmpty()) return refuse(PassphraseUnlockException.Reason.INCOMPLETE_KEY_CHECK)
        val format = KeyCheckFormat.ofLegacyKeyCheck(metadata["encryption_key_check_version"])
            ?: return refuse(PassphraseUnlockException.Reason.UNSUPPORTED_KEY_CHECK_FORMAT)
        if (salt.size != Argon2id.SALT_BYTES) throw PassphraseUnlockException(PassphraseUnlockException.Reason.INVALID_SALT)

        val keys = derivation.legacyMasterKey(passphrase, salt)
        if (!KeyCheck.verify(keys, keyCheck, keyCheckIv, account.userId, format)) {
            keys.wipe()
            return null
        }
        return LegacyUnlock(keys, LegacyKeyCheckFields(keyCheck, keyCheckIv, format))
    }
}
