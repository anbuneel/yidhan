import Foundation

/// Unlock with a passphrase (`passphraseUnlock` in `src/services/vaultUnlock.ts`).
///
/// **This never writes.** It takes metadata, or a reader that can only read. The web
/// starts a migration and a key-check upgrade from inside its unlock; here those are
/// separate procedures (`VaultMigration`, `LegacyKeyCheckUpgrade`) that need a store and
/// a ticket from `FollowUp`. A caller that never calls them makes zero writes, which is
/// what milestone 166 does.
///
/// Each call runs Argon2id once, or twice when a vault is present and does not open.
/// Call it off the main thread.
public enum PassphraseUnlock {
    /// How the keys were reached.
    public enum Path: Sendable, Equatable {
        /// The vault opened.
        case vault
        /// No usable vault; the legacy derivation verified.
        case legacy
        /// A valid vault did not open with this passphrase, and the legacy derivation
        /// verified. The vault is damaged or out of step. It is left alone.
        case legacyFallback
    }

    public struct Unlocked: Sendable {
        /// The account's keys. They have passed a key check.
        public let keys: MasterKey
        public let path: Path
        /// What a caller that is allowed to write could do next. Read-only callers
        /// ignore it.
        public let followUp: FollowUp
    }

    public struct FollowUp: Sendable {
        /// Set when the account has no vault at all: what `VaultMigration.migrate` needs.
        /// Nil when a vault exists in any form, a broken one included, so a vault this
        /// build cannot read is never replaced.
        public let migration: VaultMigration.Ticket?
        /// Set when the legacy key check verified in the old v1 format.
        public let legacyKeyCheckUpgrade: LegacyKeyCheckUpgrade.Ticket?
        /// Offer a recovery key: the vault opened and holds no recovery wrap, or the
        /// account is about to migrate. Never when a recovery wrap exists in any form.
        public let offerRecoveryKey: Bool

        /// Wipes the key copy in each ticket. A wiped ticket's procedure throws
        /// `KeyMemoryError.wiped` and writes nothing. The unlocked `keys` are not touched.
        public func wipe() {
            migration?.wipe()
            legacyKeyCheckUpgrade?.wipe()
        }
    }

    public enum Outcome: Sendable {
        case unlocked(Unlocked)
        /// Nothing unlocked. Also the answer when a vault is present, did not open, and
        /// the legacy fields are missing, unknown or retired.
        case wrongPassphrase
    }

    /// The account cannot be unlocked with any passphrase as its metadata stands.
    public enum Failure: Error, Equatable, Sendable {
        /// No `encryption_salt`: encryption was never set up for this account.
        case notSetUp
        /// `encryption_salt` is not base64, or is not 16 bytes where the legacy
        /// derivation needs it.
        case invalidSalt
        /// No usable vault, and the legacy key check is missing.
        case incompleteKeyCheck
        /// No usable vault, and `encryption_key_check_version` is one this build does
        /// not know.
        case unsupportedKeyCheckFormat
    }

    /// Reads the account, then unlocks. The reader cannot write.
    public static func unlock(passphrase: String, reader: some AccountMetadataReader) async throws -> Outcome {
        try unlock(passphrase: passphrase, account: try await reader.readAccount())
    }

    /// Unlocks from metadata the caller already holds. Design §3.3: the wrapped key
    /// first, then the legacy derivation.
    ///
    /// The passphrase is converted to bytes once, here, and those bytes are wiped when
    /// the call returns. The returned keys and each follow-up ticket are separate copies:
    /// wipe `keys` on lock and sign-out, and wipe or drop the tickets once used.
    public static func unlock(passphrase: String, account: AccountMetadata) throws -> Outcome {
        let bytes = PassphraseBytes(passphrase)
        defer { bytes.wipe() }
        return try unlock(passphrase: bytes, account: account)
    }

    static func unlock(passphrase: PassphraseBytes, account: AccountMetadata) throws -> Outcome {
        let metadata = account.metadata
        let userId = account.userId

        guard let storedSalt = metadata["encryption_salt"], storedSalt.isTruthy else { throw Failure.notSetUp }
        guard let saltText = storedSalt.stringValue, let salt = Base64.decode(saltText) else { throw Failure.invalidSalt }

        let legacyFormat = KeyCheckFormat.ofLegacyKeyCheck(stored: metadata["encryption_key_check_version"])
        let vaultRead = VaultMetadata.read(metadata["vault"])

        if case .valid(let vault) = vaultRead {
            if let keys = try VaultBuilder.unlockVault(passphrase: passphrase, vault: vault, userId: userId) {
                let recovery = RecoveryWrapMetadata.read(metadata["vault"]?.objectValue?["recoveryWrap"])
                return .unlocked(Unlocked(
                    keys: keys,
                    path: .vault,
                    followUp: FollowUp(migration: nil, legacyKeyCheckUpgrade: nil, offerRecoveryKey: recovery == .absent)
                ))
            }
            // A wrong passphrase, or a vault that does not open. The legacy fields still
            // describe the same K unless the passphrase was changed, so try them before
            // answering: a broken vault must not lock the user out. The vault is never
            // written over here, and no migration is offered.
            guard
                let legacy = try unlockWithLegacyKeys(
                    passphrase: passphrase, salt: salt, account: account, format: legacyFormat, throwOnBadMetadata: false
                )
            else {
                return .wrongPassphrase
            }
            return .unlocked(Unlocked(
                keys: legacy.keys,
                path: .legacyFallback,
                followUp: FollowUp(migration: nil, legacyKeyCheckUpgrade: legacy.upgrade, offerRecoveryKey: false)
            ))
        }

        // No usable vault. The legacy path is the only path, so missing or unknown
        // key-check metadata is an error, not a wrong passphrase.
        guard
            let legacy = try unlockWithLegacyKeys(
                passphrase: passphrase, salt: salt, account: account, format: legacyFormat, throwOnBadMetadata: true
            )
        else {
            return .wrongPassphrase
        }
        // Only an absent vault migrates. An unsupported or malformed one stays as it is.
        let absent = vaultRead == .absent
        return .unlocked(Unlocked(
            keys: legacy.keys,
            path: .legacy,
            followUp: FollowUp(
                migration: absent
                    ? VaultMigration.Ticket(userId: userId, master: try legacy.keys.copy(), legacySalt: salt, legacyKeyCheck: legacy.keyCheck)
                    : nil,
                legacyKeyCheckUpgrade: legacy.upgrade,
                offerRecoveryKey: absent
            )
        ))
    }

    private struct LegacyUnlock {
        let keys: MasterKey
        let keyCheck: LegacyKeyCheckFields
        let upgrade: LegacyKeyCheckUpgrade.Ticket?
    }

    /// Derive from `encryption_salt` and verify `encryption_key_check`
    /// (`unlockWithLegacyKeys`). Nil for a wrong passphrase.
    private static func unlockWithLegacyKeys(
        passphrase: PassphraseBytes,
        salt: Data,
        account: AccountMetadata,
        format: KeyCheckFormat?,
        throwOnBadMetadata: Bool
    ) throws -> LegacyUnlock? {
        guard
            let keyCheck = account.metadata["encryption_key_check"]?.stringValue, !keyCheck.isEmpty,
            let keyCheckIv = account.metadata["encryption_key_check_iv"]?.stringValue, !keyCheckIv.isEmpty
        else {
            if throwOnBadMetadata { throw Failure.incompleteKeyCheck }
            return nil
        }
        guard let format else {
            if throwOnBadMetadata { throw Failure.unsupportedKeyCheckFormat }
            return nil
        }
        guard salt.count == KeyDerivation.saltByteCount else { throw Failure.invalidSalt }

        let keys = try KeyDerivation.legacyMasterKey(passphrase: passphrase, salt: salt)
        guard KeyCheck.verify(keys: keys, keyCheck: keyCheck, keyCheckIv: keyCheckIv, userId: account.userId, format: format) else {
            return nil
        }
        let verified = LegacyKeyCheckFields(keyCheck: keyCheck, keyCheckIv: keyCheckIv, format: format)
        return LegacyUnlock(
            keys: keys,
            keyCheck: verified,
            upgrade: format == .current ? nil : LegacyKeyCheckUpgrade.Ticket(userId: account.userId, keys: try keys.copy(), verified: verified)
        )
    }
}
