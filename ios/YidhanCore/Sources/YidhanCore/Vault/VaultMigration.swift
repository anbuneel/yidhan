import Foundation

/// Migrating an account that has no vault: wrap its existing `K` under a KEK from the
/// passphrase and store it as `user_metadata.vault` (`migrateToWrappedKey` in
/// `src/services/vaultUnlock.ts`, design §3.1).
///
/// This writes. It is never called from an unlock: the caller chooses to run it, with
/// the ticket a legacy unlock returned.
public enum VaultMigration {
    /// What a migration needs besides the passphrase. Only a legacy unlock of an account
    /// with no vault makes one.
    public struct Ticket: Sendable {
        let userId: LowercaseUUID
        let master: MasterKey
        let legacySalt: Data
        /// The legacy key check the unlock verified. `K` must still open it before
        /// anything is wrapped.
        let legacyKeyCheck: LegacyKeyCheckFields

        /// Zeroes this ticket's copy of `K`. `migrate` then throws `KeyMemoryError.wiped`
        /// and writes nothing. Dropping the ticket wipes it too.
        public func wipe() {
            master.wipe()
        }
    }

    public enum Outcome: Sendable, Equatable {
        /// A complete vault was written and read back.
        case migrated
        /// A vault was already stored, in any form. Nothing was written. A vault this
        /// build cannot read counts: it is not replaced.
        case vaultAlreadyPresent
        /// Another account is signed in now. Nothing was written.
        case accountChanged
    }

    /// One write that carries the whole vault, so an interruption leaves either no vault
    /// or a complete one. The legacy fields are not touched. Runs Argon2id once.
    public static func migrate(
        _ ticket: Ticket,
        passphrase: String,
        store: some AccountMetadataStore
    ) async throws -> Outcome {
        try await migrate(ticket, passphrase: passphrase, store: store, now: Date(), random: .system)
    }

    static func migrate(
        _ ticket: Ticket,
        passphrase: String,
        store: some AccountMetadataStore,
        now: Date,
        random: VaultRandom
    ) async throws -> Outcome {
        guard !ticket.master.isWiped else { throw KeyMemoryError.wiped }
        let bytes = PassphraseBytes(passphrase)
        defer { bytes.wipe() }
        let vault = try VaultBuilder.migratedVault(
            passphrase: bytes,
            master: ticket.master,
            legacySalt: ticket.legacySalt,
            userId: ticket.userId,
            legacyKeyCheck: ticket.legacyKeyCheck,
            now: now,
            random: random
        )

        // The session may have changed while Argon2id ran. A vault written into another
        // account would not unwrap there, because the AAD binds the user id.
        let current = try await store.readAccount()
        // A lock while the read was in flight wipes the ticket. Stop before writing.
        guard !ticket.master.isWiped else { throw KeyMemoryError.wiped }
        guard current.userId == ticket.userId else { return .accountChanged }
        // Another device may have migrated meanwhile. Anything but "absent" stops here,
        // an unsupported or malformed vault included.
        guard VaultMetadata.read(current.metadata["vault"]) == .absent else { return .vaultAlreadyPresent }

        try await store.writeMetadata(["vault": .object(vault.jsonFields)])

        // The migration is done when a complete vault reads back.
        let after = try await store.readAccount()
        guard case .valid = VaultMetadata.read(after.metadata["vault"]) else { throw VaultProcedureError.notPersisted }
        return .migrated
    }
}

/// Rewriting a v1-format legacy key check in the current format
/// (`upgradeLegacyKeyCheck` in `src/services/vaultUnlock.ts`).
///
/// This writes. It is never called from an unlock.
public enum LegacyKeyCheckUpgrade {
    /// Only a legacy unlock that verified a v1 key check makes one.
    public struct Ticket: Sendable {
        let userId: LowercaseUUID
        let keys: MasterKey
        /// The stored key check the unlock verified.
        let verified: LegacyKeyCheckFields

        /// Zeroes this ticket's copy of `K`. `upgrade` then throws `KeyMemoryError.wiped`
        /// and writes nothing. Dropping the ticket wipes it too.
        public func wipe() {
            keys.wipe()
        }
    }

    public enum Outcome: Sendable, Equatable {
        case upgraded
        /// Another account is signed in now. Nothing was written.
        case accountChanged
        /// The stored legacy key check is no longer the one the unlock verified. Nothing
        /// was written.
        case keyCheckChanged
    }

    /// Writes the three legacy key-check fields and nothing else.
    ///
    /// The web writes without reading first. This reads fresh and stops if the stored
    /// key check changed since the unlock: a passphrase change on another device retires
    /// the legacy key check, and writing a working one back over it would let the old
    /// passphrase unlock again through the legacy fallback.
    public static func upgrade(_ ticket: Ticket, store: some AccountMetadataStore) async throws -> Outcome {
        try await upgrade(ticket, store: store, random: .system)
    }

    static func upgrade(_ ticket: Ticket, store: some AccountMetadataStore, random: VaultRandom) async throws -> Outcome {
        guard !ticket.keys.isWiped else { throw KeyMemoryError.wiped }
        let current = try await store.readAccount()
        guard current.userId == ticket.userId else { return .accountChanged }
        guard
            let storedCheck = current.metadata["encryption_key_check"]?.stringValue,
            let storedIv = current.metadata["encryption_key_check_iv"]?.stringValue,
            sameStoredString(storedCheck, ticket.verified.keyCheck),
            sameStoredString(storedIv, ticket.verified.keyCheckIv),
            KeyCheckFormat.ofLegacyKeyCheck(stored: current.metadata["encryption_key_check_version"]) == ticket.verified.format
        else {
            return .keyCheckChanged
        }

        let sealed = try KeyCheck.create(key: try ticket.keys.encryptionKey, userId: ticket.userId, iv: random.bytes(AESGCM.ivByteCount))
        let fields = LegacyKeyCheckFields(keyCheck: sealed.keyCheck, keyCheckIv: sealed.keyCheckIv, format: sealed.format)
        try await store.writeMetadata(fields.jsonFields)
        return .upgraded
    }
}
