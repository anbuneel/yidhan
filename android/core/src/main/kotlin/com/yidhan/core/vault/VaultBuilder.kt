package com.yidhan.core.vault

import com.yidhan.core.crypto.AesGcm
import com.yidhan.core.crypto.Argon2id
import com.yidhan.core.crypto.Base64
import com.yidhan.core.crypto.KeyCheck
import com.yidhan.core.crypto.KeyCheckFormat
import com.yidhan.core.crypto.KeyDerivation
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.MasterKey
import com.yidhan.core.crypto.PassphraseBytes
import com.yidhan.core.crypto.SecureBytes
import com.yidhan.core.crypto.VaultUnwrapException
import com.yidhan.core.crypto.VaultWrap
import java.security.SecureRandom
import java.time.Clock
import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.Locale
import kotlin.coroutines.cancellation.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * The pure half of the vault: opening one, and building the three kinds the web writes
 * (`src/lib/vaultKey.ts`). No store and no network. The procedures that read and write
 * account metadata are in the files beside this one.
 *
 * Random bytes are drawn in the web's order, so the same fixed bytes build the same vault on
 * both sides. The vectors check that.
 *
 * [unlockVault] and the three builders run Argon2id: call them through [deriving].
 */
internal class VaultBuilder(private val derivation: KeyDerivation) {
    // Opening

    /**
     * Unlock through the vault: derive the KEK, unwrap `K`, verify the vault key check under
     * `K`. Null when the passphrase does not open this vault.
     */
    fun unlockVault(passphrase: PassphraseBytes, vault: VaultMetadata, userId: LowercaseUuid): MasterKey? {
        // VaultMetadata.read has checked that kekSalt is 16 bytes.
        val kekSalt = Base64.decode(vault.kekSalt) ?: return null
        return derivation.keyEncryptionKey(passphrase, kekSalt).use { openVault(it, vault, userId) }
    }

    // Building

    /**
     * The vault for a first migration (`buildMigratedVault`). Refuses unless `K` opens the
     * legacy key check: zeroed or foreign bytes are never wrapped.
     */
    fun migratedVault(
        passphrase: PassphraseBytes,
        master: MasterKey,
        legacySalt: ByteArray,
        userId: LowercaseUuid,
        legacyKeyCheck: LegacyKeyCheckFields,
        clock: Clock,
        random: VaultRandom,
    ): VaultMetadata {
        val verifies = KeyCheck.verify(master, legacyKeyCheck.keyCheck, legacyKeyCheck.keyCheckIv, userId, legacyKeyCheck.format)
        if (!verifies) throw VaultProcedureException(VaultProcedureException.Reason.KEYS_DO_NOT_VERIFY)
        return firstVault(passphrase, master, legacySalt, userId, clock, random)
    }

    class NewVault(
        /** 64 random bytes, never derived from the passphrase. The holder wipes it. */
        val master: MasterKey,
        /** A fresh `encryption_salt`. It marks the account as set up. */
        val legacySalt: ByteArray,
        /** Without `recoveryWrap`: the caller adds it in the same write. */
        val vault: VaultMetadata,
        /** A legacy key check that no passphrase verifies. */
        val retiredLegacyKeyCheck: LegacyKeyCheckFields,
    )

    /** The vault for an account being set up (`buildNewVault`). */
    fun newVault(passphrase: PassphraseBytes, userId: LowercaseUuid, clock: Clock, random: VaultRandom): NewVault {
        val master = MasterKey.owning(SecureBytes.owning(random.bytes(MasterKey.BYTES)))
        try {
            val legacySalt = random.bytes(Argon2id.SALT_BYTES)
            val vault = firstVault(passphrase, master, legacySalt, userId, clock, random)
            return NewVault(master, legacySalt, vault, retiredLegacyKeyCheck(userId, random))
        } catch (error: Throwable) {
            master.wipe()
            throw error
        }
    }

    class Rewrapped(
        /** Without `recoveryWrap`: the caller carries the stored one over. */
        val vault: VaultMetadata,
        /**
         * A legacy key check that no passphrase verifies. Without it in the same write, the
         * old passphrase still unlocks through the legacy fallback.
         */
        val retiredLegacyKeyCheck: LegacyKeyCheckFields,
    )

    /**
     * The vault for a new passphrase (`rewrapVault`). `K` does not change. `wrapVersion` and
     * `keyCheckVersion` each rise by one; `migratedAt` stays.
     */
    fun rewrappedVault(
        passphrase: PassphraseBytes,
        master: MasterKey,
        vault: VaultMetadata,
        legacySalt: ByteArray,
        userId: LowercaseUuid,
        random: VaultRandom,
    ): Rewrapped {
        if (!opensKeyCheck(master, vault, userId)) throw VaultProcedureException(VaultProcedureException.Reason.KEYS_DO_NOT_VERIFY)
        val next = seal(
            passphrase, master, userId, random,
            saltsToAvoid = listOfNotNull(legacySalt, Base64.decode(vault.kekSalt)),
            wrapVersion = vault.wrapVersion + 1,
            keyCheckVersion = vault.keyCheckVersion + 1,
            migratedAt = vault.migratedAt,
        )
        return Rewrapped(next, retiredLegacyKeyCheck(userId, random))
    }

    /** The migration and a new account share this, so the two always write the same vault. */
    private fun firstVault(
        passphrase: PassphraseBytes,
        master: MasterKey,
        legacySalt: ByteArray,
        userId: LowercaseUuid,
        clock: Clock,
        random: VaultRandom,
    ) = seal(
        passphrase, master, userId, random,
        saltsToAvoid = listOf(legacySalt),
        wrapVersion = 1,
        keyCheckVersion = 1,
        migratedAt = clock.isoNow(),
    )

    /**
     * Wraps `K` under a KEK from [passphrase] and a fresh `kekSalt`, with a key check under
     * `K`. Returned only once it has opened again with this KEK to the same `K`.
     */
    private fun seal(
        passphrase: PassphraseBytes,
        master: MasterKey,
        userId: LowercaseUuid,
        random: VaultRandom,
        saltsToAvoid: List<ByteArray>,
        wrapVersion: Int,
        keyCheckVersion: Int,
        migratedAt: String,
    ): VaultMetadata {
        // Two random salts will not collide, but the check costs nothing.
        var kekSalt = random.bytes(Argon2id.SALT_BYTES)
        while (saltsToAvoid.any { it.contentEquals(kekSalt) }) kekSalt = random.bytes(Argon2id.SALT_BYTES)

        return derivation.keyEncryptionKey(passphrase, kekSalt).use { kek ->
            val wrapped = VaultWrap.wrap(master, kek, userId, wrapVersion, random.bytes(AesGcm.IV_BYTES))
            val keyCheck = keyCheckUnder(master, userId, random)
            val vault = VaultMetadata(
                wrapVersion = wrapVersion,
                kekSalt = Base64.encode(kekSalt),
                wrappedKey = wrapped.wrappedKey,
                wrapIv = wrapped.wrapIv,
                keyCheck = keyCheck.keyCheck,
                keyCheckIv = keyCheck.keyCheckIv,
                keyCheckVersion = keyCheckVersion,
                migratedAt = migratedAt,
                recoveryWrap = null,
            )
            val opens = openVault(kek, vault, userId)?.use { it.sameKeyAs(master) } ?: false
            if (!opens) throw VaultProcedureException(VaultProcedureException.Reason.SELF_CHECK_FAILED)
            vault
        }
    }

    companion object {
        fun openVault(kek: SecureBytes, vault: VaultMetadata, userId: LowercaseUuid): MasterKey? {
            val master = try {
                VaultWrap.unwrap(vault.wrappedKey, vault.wrapIv, vault.wrapVersion, kek, userId)
            } catch (_: VaultUnwrapException) {
                return null
            }
            return verified(master, vault, userId)
        }

        /** Unlock with a recovery key: unwrap `K`, then verify the vault key check under it. */
        fun openVault(recoveryKey: RecoveryKey, vault: VaultMetadata, userId: LowercaseUuid): MasterKey? {
            val master = RecoveryWrap.unwrap(vault.recoveryWrap ?: return null, recoveryKey, userId) ?: return null
            return verified(master, vault, userId)
        }

        /** Every unlock path ends here. Wipes [master] and gives null when it does not verify. Not private, for its test. */
        internal fun verified(master: MasterKey, vault: VaultMetadata, userId: LowercaseUuid): MasterKey? {
            if (opensKeyCheck(master, vault, userId)) return master
            master.wipe()
            return null
        }

        /** Whether [master] opens the vault key check. Always format v2, whatever the counter says. */
        fun opensKeyCheck(master: MasterKey, vault: VaultMetadata, userId: LowercaseUuid): Boolean =
            KeyCheck.verify(master, vault.keyCheck, vault.keyCheckIv, userId, KeyCheckFormat.ofVaultKeyCheck(vault.keyCheckVersion))

        fun keyCheckUnder(master: MasterKey, userId: LowercaseUuid, random: VaultRandom): KeyCheck.Sealed =
            master.withEncryptionKey { KeyCheck.create(it, userId, random.bytes(AesGcm.IV_BYTES)) }

        /**
         * A key check under a random key that is thrown away (`createRetiredLegacyKeyCheck`).
         * Written over `encryption_key_check`, it stops the legacy derivation verifying for
         * every passphrase, the old one included.
         */
        fun retiredLegacyKeyCheck(userId: LowercaseUuid, random: VaultRandom): LegacyKeyCheckFields {
            val throwaway = random.bytes(AesGcm.KEY_BYTES)
            try {
                return LegacyKeyCheckFields(KeyCheck.create(throwaway, userId, random.bytes(AesGcm.IV_BYTES)))
            } finally {
                throwaway.fill(0)
            }
        }
    }
}

/**
 * Where the vault procedures get random bytes. Tests and the vector writer pass fixed bytes,
 * so a vault built here can be compared byte for byte with one the web built from them.
 */
internal fun interface VaultRandom {
    fun bytes(count: Int): ByteArray

    companion object {
        private val secure = SecureRandom()

        val SYSTEM = VaultRandom { count -> ByteArray(count).also(secure::nextBytes) }
    }
}

private val ISO_MILLISECONDS = DateTimeFormatter.ofPattern("uuuu-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.ROOT).withZone(ZoneOffset.UTC)

/** As `Date.prototype.toISOString` prints it. `Instant.toString` drops zero milliseconds. */
internal fun Instant.isoMilliseconds(): String = ISO_MILLISECONDS.format(this)

internal fun Clock.isoNow(): String = instant().isoMilliseconds()

/**
 * Runs [block], which derives a key, off the calling thread: Argon2id takes long enough to
 * freeze a screen. If the caller is cancelled meanwhile, keys in the result are closed, since
 * nobody receives them.
 */
internal suspend fun <R : Any> deriving(block: () -> R): R {
    var result: R? = null
    try {
        withContext(Dispatchers.Default) { result = block() }
    } catch (error: CancellationException) {
        (result as? AutoCloseable)?.close()
        throw error
    }
    return checkNotNull(result)
}
