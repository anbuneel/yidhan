import Foundation

/// Setting up a new account straight into the wrapped vault, with a recovery key, in one
/// write (`src/services/accountSetup.ts`).
///
/// `prepare` makes `K`, wraps it under the passphrase and keeps everything in memory.
/// Nothing is written until `commit`, which the caller runs once the writer has typed
/// the recovery key back. So there is no state in which the account has a vault and no
/// recovery key.
///
/// The keys are not handed out until `commit` has read its own write back.
public actor AccountSetup {
    /// The first recovery key an account has.
    static let firstRecoveryVersion = 1

    private let userId: LowercaseUUID
    // Internal, not private, so the key-memory tests can show `discard()` wipes them.
    let built: VaultBuilder.NewVault
    private let random: VaultRandom
    private let now: Date

    private(set) var recoveryKey: RecoveryKey
    /// The recovery wrap the last commit sent, so a write that landed and was reported
    /// as an error is recognised on the retry.
    private var written: RecoveryWrapMetadata?
    private var writeAttempted = false
    private var committed = false
    /// A read showed exactly this setup on the server, whether or not `commit` then handed
    /// out the keys.
    private(set) var isStored = false
    private var discarded = false

    /// Makes `K` and wraps it under `passphrase`. Runs Argon2id once; call it off the
    /// main thread. Refuses a passphrase that fails the policy.
    public static func prepare(passphrase: String, userId: LowercaseUUID) throws -> AccountSetup {
        try prepare(passphrase: passphrase, userId: userId, now: Date(), random: .system)
    }

    static func prepare(passphrase: String, userId: LowercaseUUID, now: Date, random: VaultRandom) throws -> AccountSetup {
        if let violation = PassphrasePolicy.validate(passphrase) { throw violation }
        let bytes = PassphraseBytes(passphrase)
        defer { bytes.wipe() }
        // The web draws K, the salts and the IVs first, and the recovery key when the
        // writer reaches step 2.
        let built = try VaultBuilder.newVault(passphrase: bytes, userId: userId, now: now, random: random)
        return AccountSetup(userId: userId, built: built, recoveryKey: RecoveryKey(randomBytes: random), now: now, random: random)
    }

    private init(userId: LowercaseUUID, built: VaultBuilder.NewVault, recoveryKey: RecoveryKey, now: Date, random: VaultRandom) {
        self.userId = userId
        self.built = built
        self.recoveryKey = recoveryKey
        self.now = now
        self.random = random
    }

    /// The recovery key, grouped, to show once. Nothing else keeps it. Empty after
    /// `discard()`.
    public var recoveryKeyText: String { recoveryKey.text }

    /// Replaces the recovery key with a new one and returns its text. Refused once a
    /// write has been sent: the server may hold the first key's wrap, so that write is
    /// retried, never replaced.
    public func newRecoveryKey() throws -> String {
        guard !discarded else { throw VaultProcedureError.discarded }
        guard !committed else { throw VaultProcedureError.alreadySetUp }
        guard !writeAttempted else { throw VaultProcedureError.writeAlreadySent }
        recoveryKey = RecoveryKey(randomBytes: random)
        return recoveryKey.text
    }

    /// The write that sets the account up: `encryption_salt`, a retired legacy key
    /// check, `encryption_version: 1` and the vault with its recovery wrap, together.
    /// Returns the account's keys once a read-back shows exactly this setup stored.
    ///
    /// Can be retried after a failure; the same wraps are written. Refuses when the
    /// account was set up elsewhere meanwhile, or holds a vault of any kind.
    public func commit(store: some AccountMetadataStore) async throws -> MasterKey {
        guard !discarded else { throw VaultProcedureError.discarded }
        // Each caller gets its own copy, so wiping it on lock does not wipe this one.
        if committed { return try built.master.copy() }
        // Taken before the first await: the actor can run `newRecoveryKey` or `discard`
        // while this is suspended.
        let recoveryKey = self.recoveryKey

        let before = try await readOwnAccount(store)
        // `discard` wipes the keys, so check before using them.
        guard !discarded else { throw VaultProcedureError.discarded }
        if let written, holdsSetup(before.metadata, recoveryWrap: written) {
            // The last attempt landed and only its confirmation was lost.
        } else {
            if before.metadata["encryption_salt"]?.isTruthy == true {
                // Set up on another device since this screen opened. Never write over
                // it: notes may already be written under that key.
                throw VaultProcedureError.alreadySetUp
            }
            switch VaultMetadata.read(before.metadata["vault"]) {
            case .absent:
                break
            case .valid:
                throw VaultProcedureError.alreadySetUp
            case .unsupported, .malformed:
                throw VaultProcedureError.unreadableStoredValue
            }

            let recoveryWrap = try written ?? RecoveryWrap.wrap(
                built.master,
                recoveryKey: recoveryKey,
                userId: userId,
                recoveryVersion: AccountSetup.firstRecoveryVersion,
                now: now,
                random: random
            )
            // Self-check before writing: the wrap must open with this key to these bytes.
            guard
                let reopened = RecoveryWrap.unwrap(recoveryWrap, recoveryKey: recoveryKey, userId: userId),
                reopened.sameKey(as: built.master)
            else {
                throw VaultProcedureError.selfCheckFailed
            }
            // `newRecoveryKey` or `discard` may have run while this was suspended. The
            // key on screen must be the key whose wrap is written.
            guard !discarded, self.recoveryKey.storage.constantTimeEquals(recoveryKey.storage) else {
                throw VaultProcedureError.discarded
            }

            written = recoveryWrap
            writeAttempted = true
            try await store.writeMetadata(AccountSetup.patch(built: built, recoveryWrap: recoveryWrap))
        }

        let after = try await readOwnAccount(store)
        guard let written, holdsSetup(after.metadata, recoveryWrap: written) else {
            throw VaultProcedureError.notPersisted
        }
        isStored = true
        // Put away while the write was in flight. The account is set up on the server;
        // the next sign-in unlocks it.
        guard !discarded else { throw VaultProcedureError.discarded }

        committed = true
        return try built.master.copy()
    }

    /// Stops this setup and wipes its copy of `K` and the recovery key. A later
    /// `commit` throws. A write already in flight may still land. Keys a `commit`
    /// already returned are the caller's own copies and are not touched.
    public func discard() {
        discarded = true
        built.master.wipe()
        recoveryKey.wipe()
    }

    /// True once a commit has sent its write, landed or not. From then on the server may
    /// hold this setup, so the caller must not put it away to start another.
    public var hasSentWrite: Bool { writeAttempted }

    /// The one write. The vault key check travels with the vault and the recovery wrap
    /// with both, so the account is never half set up.
    static func patch(built: VaultBuilder.NewVault, recoveryWrap: RecoveryWrapMetadata) -> [String: JSONValue] {
        var vault = built.vault.jsonFields
        vault["recoveryWrap"] = recoveryWrap.jsonObject
        var patch = built.retiredLegacyKeyCheck.jsonFields
        patch["encryption_salt"] = .string(Base64.encode(built.legacySalt))
        patch["encryption_version"] = .integer(1)
        patch["vault"] = .object(vault)
        return patch
    }

    private func readOwnAccount(_ store: some AccountMetadataStore) async throws -> AccountMetadata {
        let account = try await store.readAccount()
        guard account.userId == userId else { throw VaultProcedureError.accountChanged }
        return account
    }

    /// Whether `metadata` holds exactly the setup this device wrote (`holdsSetup`).
    private func holdsSetup(_ metadata: [String: JSONValue], recoveryWrap: RecoveryWrapMetadata) -> Bool {
        guard
            let salt = metadata["encryption_salt"]?.stringValue,
            sameStoredString(salt, Base64.encode(built.legacySalt)),
            case .valid(let stored) = VaultMetadata.read(metadata["vault"]),
            sameStoredString(stored.wrappedKey, built.vault.wrappedKey),
            sameStoredString(stored.keyCheck, built.vault.keyCheck),
            let storedRecovery = stored.recoveryWrap,
            sameStoredString(storedRecovery.wrappedKey, recoveryWrap.wrappedKey)
        else {
            return false
        }
        return true
    }
}
