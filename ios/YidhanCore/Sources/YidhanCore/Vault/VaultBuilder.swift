import CryptoKit
import Foundation

/// The pure half of the vault: opening one, and building the three kinds the web writes
/// (`src/lib/vaultKey.ts`). No store and no network here. The procedures that read and
/// write account metadata are in the files beside this one.
///
/// Random bytes are drawn in the web's order, so the same fixed bytes build the same
/// vault on both sides. The vectors check that.
enum VaultBuilder {
    /// `wrapVersion` a first vault starts at.
    static let initialWrapVersion = 1
    /// `keyCheckVersion` a first vault starts at. A counter, not the format.
    static let initialKeyCheckVersion = 1
    static let legacySaltByteCount = 16

    enum Failure: Error, Equatable {
        /// `K` does not open the legacy key check, so it is not this account's key.
        case masterDoesNotVerifyLegacyKeyCheck
        /// `K` does not open the vault key check, so it is not this vault's key.
        case masterDoesNotVerifyVaultKeyCheck
        /// The vault just built did not open again to the same `K`. It is never returned.
        case builtVaultDidNotReopen
    }

    // MARK: Opening

    /// Unlock through the vault: derive the KEK, unwrap `K`, verify the vault key check
    /// under `K`. Nil when the passphrase does not open this vault.
    static func unlockVault(passphrase: PassphraseBytes, vault: VaultMetadata, userId: LowercaseUUID) throws -> MasterKey? {
        // `VaultMetadata.read` has checked that kekSalt is 16 bytes.
        guard let kekSalt = Base64.decode(vault.kekSalt) else { return nil }
        let kek = try KeyDerivation.keyEncryptionKey(passphrase: passphrase, kekSalt: kekSalt)
        return openVault(kek: kek, vault: vault, userId: userId)
    }

    static func openVault(kek: SymmetricKey, vault: VaultMetadata, userId: LowercaseUUID) -> MasterKey? {
        guard
            let master = try? VaultWrap.unwrap(
                wrappedKey: vault.wrappedKey,
                wrapIv: vault.wrapIv,
                wrapVersion: vault.wrapVersion,
                kek: kek,
                userId: userId
            )
        else {
            return nil
        }
        return masterVerifiesVault(master, vault: vault, userId: userId) ? master : nil
    }

    /// Whether `K` opens the vault key check. Every unlock path ends here, the recovery
    /// key included. The format is always v2, whatever `keyCheckVersion` says.
    static func masterVerifiesVault(_ master: MasterKey, vault: VaultMetadata, userId: LowercaseUUID) -> Bool {
        KeyCheck.verify(
            keys: master,
            keyCheck: vault.keyCheck,
            keyCheckIv: vault.keyCheckIv,
            userId: userId,
            format: .ofVaultKeyCheck(keyCheckVersion: vault.keyCheckVersion)
        )
    }

    /// Unlock with a recovery key: unwrap `K`, then verify the vault key check under it.
    static func openVault(recoveryKey: RecoveryKey, vault: VaultMetadata, userId: LowercaseUUID) -> MasterKey? {
        guard
            let recoveryWrap = vault.recoveryWrap,
            let master = RecoveryWrap.unwrap(recoveryWrap, recoveryKey: recoveryKey, userId: userId),
            masterVerifiesVault(master, vault: vault, userId: userId)
        else {
            return nil
        }
        return master
    }

    // MARK: Building

    /// The vault for a first migration (`buildMigratedVault`). Refuses unless `K` opens
    /// the legacy key check: zeroed or foreign bytes are never wrapped.
    static func migratedVault(
        passphrase: PassphraseBytes,
        master: MasterKey,
        legacySalt: Data,
        userId: LowercaseUUID,
        legacyKeyCheck: LegacyKeyCheckFields,
        now: Date,
        random: VaultRandom
    ) throws -> VaultMetadata {
        let legacyOk = KeyCheck.verify(
            keys: master,
            keyCheck: legacyKeyCheck.keyCheck,
            keyCheckIv: legacyKeyCheck.keyCheckIv,
            userId: userId,
            format: legacyKeyCheck.format
        )
        guard legacyOk else { throw Failure.masterDoesNotVerifyLegacyKeyCheck }
        return try sealVault(passphrase: passphrase, master: master, legacySalt: legacySalt, userId: userId, now: now, random: random)
    }

    struct NewVault: Sendable {
        /// 64 random bytes. Never derived from the passphrase.
        let master: MasterKey
        /// A fresh `encryption_salt`. It marks the account as set up.
        let legacySalt: Data
        /// Without `recoveryWrap`: the caller adds it in the same write.
        let vault: VaultMetadata
        /// A legacy key check that no passphrase verifies.
        let retiredLegacyKeyCheck: LegacyKeyCheckFields
    }

    /// The vault for an account being set up (`buildNewVault`).
    static func newVault(passphrase: PassphraseBytes, userId: LowercaseUUID, now: Date, random: VaultRandom) throws -> NewVault {
        var masterBytes = random.bytes(MasterKey.byteCount)
        defer { masterBytes.wipeInPlace() }
        let master = try MasterKey(bytes: masterBytes)
        let legacySalt = random.bytes(legacySaltByteCount)
        let vault = try sealVault(passphrase: passphrase, master: master, legacySalt: legacySalt, userId: userId, now: now, random: random)
        return NewVault(
            master: master,
            legacySalt: legacySalt,
            vault: vault,
            retiredLegacyKeyCheck: try retiredLegacyKeyCheck(userId: userId, random: random)
        )
    }

    struct Rewrapped: Sendable {
        /// Without `recoveryWrap`: the caller carries the stored one over.
        let vault: VaultMetadata
        /// A legacy key check that no passphrase verifies. Without it in the same write,
        /// the old passphrase still unlocks through the legacy fallback.
        let retiredLegacyKeyCheck: LegacyKeyCheckFields
    }

    /// The vault for a new passphrase (`rewrapVault`). `K` does not change. `wrapVersion`
    /// and `keyCheckVersion` each rise by one; `migratedAt` stays.
    static func rewrappedVault(
        passphrase: PassphraseBytes,
        master: MasterKey,
        vault: VaultMetadata,
        legacySalt: Data,
        userId: LowercaseUUID,
        random: VaultRandom
    ) throws -> Rewrapped {
        guard masterVerifiesVault(master, vault: vault, userId: userId) else {
            throw Failure.masterDoesNotVerifyVaultKeyCheck
        }

        let currentSalt = Base64.decode(vault.kekSalt)
        var kekSalt: Data
        repeat {
            kekSalt = freshKekSalt(legacySalt: legacySalt, random: random)
        } while kekSalt == currentSalt

        let kek = try KeyDerivation.keyEncryptionKey(passphrase: passphrase, kekSalt: kekSalt)
        let wrapVersion = vault.wrapVersion + 1
        let wrapped = try VaultWrap.wrap(master, kek: kek, userId: userId, wrapVersion: wrapVersion, iv: random.bytes(AESGCM.ivByteCount))
        let keyCheck = try KeyCheck.create(key: try master.encryptionKey, userId: userId, iv: random.bytes(AESGCM.ivByteCount))

        let next = VaultMetadata(
            wrapVersion: wrapVersion,
            kekSalt: Base64.encode(kekSalt),
            wrappedKey: wrapped.wrappedKey,
            wrapIv: wrapped.wrapIv,
            keyCheck: keyCheck.keyCheck,
            keyCheckIv: keyCheck.keyCheckIv,
            keyCheckVersion: vault.keyCheckVersion + 1,
            migratedAt: vault.migratedAt,
            recoveryWrap: nil
        )
        try confirmReopens(next, kek: kek, master: master, userId: userId)
        return Rewrapped(vault: next, retiredLegacyKeyCheck: try retiredLegacyKeyCheck(userId: userId, random: random))
    }

    /// A key check under a random key that is thrown away (`createRetiredLegacyKeyCheck`).
    /// Written over `encryption_key_check` so the legacy derivation stops verifying for
    /// every passphrase, the retired one included.
    static func retiredLegacyKeyCheck(userId: LowercaseUUID, random: VaultRandom) throws -> LegacyKeyCheckFields {
        var throwawayBytes = random.bytes(AESGCM.keyByteCount)
        defer { throwawayBytes.wipeInPlace() }
        let throwaway = SymmetricKey(data: throwawayBytes)
        let sealed = try KeyCheck.create(key: throwaway, userId: userId, iv: random.bytes(AESGCM.ivByteCount))
        return LegacyKeyCheckFields(keyCheck: sealed.keyCheck, keyCheckIv: sealed.keyCheckIv, format: sealed.format)
    }

    /// Wrap `K` under a KEK from `passphrase` and a fresh `kekSalt`, with a key check
    /// under `K`, at the first wrap version (`sealVault`). The migration and a new
    /// account share it, so the two always write the same vault.
    private static func sealVault(
        passphrase: PassphraseBytes,
        master: MasterKey,
        legacySalt: Data,
        userId: LowercaseUUID,
        now: Date,
        random: VaultRandom
    ) throws -> VaultMetadata {
        let kekSalt = freshKekSalt(legacySalt: legacySalt, random: random)
        let kek = try KeyDerivation.keyEncryptionKey(passphrase: passphrase, kekSalt: kekSalt)
        let wrapped = try VaultWrap.wrap(master, kek: kek, userId: userId, wrapVersion: initialWrapVersion, iv: random.bytes(AESGCM.ivByteCount))
        let keyCheck = try KeyCheck.create(key: try master.encryptionKey, userId: userId, iv: random.bytes(AESGCM.ivByteCount))

        let vault = VaultMetadata(
            wrapVersion: initialWrapVersion,
            kekSalt: Base64.encode(kekSalt),
            wrappedKey: wrapped.wrappedKey,
            wrapIv: wrapped.wrapIv,
            keyCheck: keyCheck.keyCheck,
            keyCheckIv: keyCheck.keyCheckIv,
            keyCheckVersion: initialKeyCheckVersion,
            migratedAt: VaultTime.isoString(now),
            recoveryWrap: nil
        )
        try confirmReopens(vault, kek: kek, master: master, userId: userId)
        return vault
    }

    /// The self-check before a built vault is returned: it must open with this KEK to
    /// exactly these 64 bytes, and its key check must verify under them.
    private static func confirmReopens(_ vault: VaultMetadata, kek: SymmetricKey, master: MasterKey, userId: LowercaseUUID) throws {
        guard
            let reopened = openVault(kek: kek, vault: vault, userId: userId),
            reopened.sameKey(as: master)
        else {
            throw Failure.builtVaultDidNotReopen
        }
    }

    /// The KEK salt must not be the legacy salt. Two random 16-byte values will not
    /// collide, but the check costs nothing.
    private static func freshKekSalt(legacySalt: Data, random: VaultRandom) -> Data {
        while true {
            let salt = random.bytes(VaultMetadata.kekSaltByteCount)
            if salt != legacySalt { return salt }
        }
    }
}
