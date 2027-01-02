import Foundation

/// Making a recovery key for an unlocked account and storing `wrap(RK, K)` as
/// `vault.recoveryWrap` (`prepareRecoveryKit` in `src/services/recoveryKit.ts`).
///
/// Each write is preceded by a fresh read and followed by a read-back. A write by another
/// device in between is caught by the store: nothing is written over it.
public actor RecoveryKit {
    /// The recovery key, grouped, to show once. Nothing else keeps it.
    public nonisolated let recoveryKeyText: String

    private let userId: LowercaseUUID
    // Internal, not private, so the key-memory tests can show `discard()` wipes them.
    let master: MasterKey
    let recoveryKey: RecoveryKey
    /// The stored wrap this kit replaces, or nil. Checked again at commit.
    private let expected: String?
    private let clientVersionGate: ClientVersionGate?
    private let random: VaultRandom
    private let now: Date
    /// Every wrap this kit sent, so a write that landed and was reported as an error is
    /// recognised on the retry. All of them hold the key on screen.
    private var written: Set<String> = []
    private var done = false

    /// Refuses up front, before any key is shown, when the account has no usable vault,
    /// when `keys` do not open it, when the stored recovery wrap is one this build
    /// cannot read, or when a recovery key exists and `replacingExisting` is false: a
    /// device with stale metadata must not silently replace a key made elsewhere.
    ///
    /// An account that has just migrated has its vault only once the migration lands.
    /// Wait for `VaultMigration.migrate` before calling this.
    public static func prepare(
        keys: MasterKey,
        userId: LowercaseUUID,
        replacingExisting: Bool = false,
        reader: some AccountMetadataReader,
        clientVersionGate: ClientVersionGate? = nil
    ) async throws -> RecoveryKit {
        try await prepare(
            keys: keys,
            userId: userId,
            replacingExisting: replacingExisting,
            reader: reader,
            clientVersionGate: clientVersionGate,
            now: Date(),
            random: .system
        )
    }

    static func prepare(
        keys: MasterKey,
        userId: LowercaseUUID,
        replacingExisting: Bool,
        reader: some AccountMetadataReader,
        clientVersionGate: ClientVersionGate? = nil,
        now: Date,
        random: VaultRandom
    ) async throws -> RecoveryKit {
        if clientVersionGate?.blocksSends == true { throw VaultProcedureError.clientOutdated }
        guard !keys.isWiped else { throw KeyMemoryError.wiped }
        let fresh = try await FreshVault.read(from: reader, userId: userId)
        // The caller's keys may have been wiped while the read was in flight. That is a
        // lock, not keys that do not match the vault.
        guard !keys.isWiped else { throw KeyMemoryError.wiped }
        guard VaultBuilder.masterVerifiesVault(keys, vault: fresh.vault, userId: userId) else {
            throw VaultProcedureError.keysDoNotVerify
        }
        var expected: String?
        switch RecoveryWrapMetadata.read(fresh.raw["recoveryWrap"]) {
        case .absent:
            expected = nil
        case .valid(let existing):
            guard replacingExisting else { throw VaultProcedureError.recoveryKeyExists }
            expected = existing.wrappedKey
        case .unsupported, .malformed:
            // Do not write over what this build cannot read.
            throw VaultProcedureError.unreadableStoredValue
        }
        // Its own copy: `discard()` wipes it, and must not wipe the caller's key.
        return RecoveryKit(userId: userId, master: try keys.copy(), recoveryKey: RecoveryKey(randomBytes: random), expected: expected, clientVersionGate: clientVersionGate, now: now, random: random)
    }

    private init(userId: LowercaseUUID, master: MasterKey, recoveryKey: RecoveryKey, expected: String?, clientVersionGate: ClientVersionGate?, now: Date, random: VaultRandom) {
        self.userId = userId
        self.master = master
        self.recoveryKey = recoveryKey
        self.expected = expected
        self.clientVersionGate = clientVersionGate
        self.now = now
        self.random = random
        recoveryKeyText = recoveryKey.text
    }

    /// Stores the wrap. Returns only once a read-back shows it on the server. Can be
    /// retried after a failure; the same key is written, and a write that already landed
    /// is not sent again.
    public func commit(store: some AccountMetadataStore) async throws {
        guard !done else { throw VaultProcedureError.discarded }
        if clientVersionGate?.blocksSends == true { throw VaultProcedureError.clientOutdated }

        let fresh = try await FreshVault.read(from: store, userId: userId)
        // `discard` wipes the keys, so check before using them.
        guard !done else { throw VaultProcedureError.discarded }
        let current = fresh.vault.recoveryWrap?.wrappedKey
        if let current, written.contains(current) {
            // The last attempt landed and only its confirmation was lost.
            finish()
            return
        }
        switch RecoveryWrapMetadata.read(fresh.raw["recoveryWrap"]) {
        case .unsupported, .malformed:
            throw VaultProcedureError.unreadableStoredValue
        case .absent, .valid:
            break
        }
        guard RecoveryKit.sameWrap(current, expected) else {
            // The recovery key changed on another device.
            throw VaultProcedureError.changedElsewhere
        }
        guard VaultBuilder.masterVerifiesVault(master, vault: fresh.vault, userId: userId) else {
            // The vault key changed on another device.
            throw VaultProcedureError.changedElsewhere
        }

        let recoveryVersion = (fresh.vault.recoveryWrap?.recoveryVersion ?? 0) + 1
        let recoveryWrap = try RecoveryWrap.wrap(master, recoveryKey: recoveryKey, userId: userId, recoveryVersion: recoveryVersion, now: now, random: random)
        // Self-check before writing: the wrap must open with this key to these bytes.
        guard
            let reopened = RecoveryWrap.unwrap(recoveryWrap, recoveryKey: recoveryKey, userId: userId),
            reopened.sameKey(as: master)
        else {
            throw VaultProcedureError.selfCheckFailed
        }
        guard !done else { throw VaultProcedureError.discarded }

        written.insert(recoveryWrap.wrappedKey)
        // The whole stored vault, with only `recoveryWrap` replaced.
        var vault = fresh.raw
        vault["recoveryWrap"] = recoveryWrap.jsonObject
        do {
            try await store.writeMetadata(["vault": .object(vault)])
        } catch VaultProcedureError.changedElsewhere {
            // Another write came first. It may be this kit's own earlier one, landing late.
            let now = try await FreshVault.read(from: store, userId: userId)
            guard let stored = now.vault.recoveryWrap?.wrappedKey, written.contains(stored) else {
                throw VaultProcedureError.changedElsewhere
            }
            finish()
            return
        }

        let after = try await FreshVault.read(from: store, userId: userId)
        guard let stored = after.vault.recoveryWrap?.wrappedKey, written.contains(stored) else {
            throw VaultProcedureError.notPersisted
        }
        finish()
    }

    /// Stops this kit and wipes its copy of `K` and the recovery key. A later `commit`
    /// throws. `recoveryKeyText` is a `String` and keeps its text.
    public func discard() {
        finish()
    }

    /// Done or discarded: nothing uses the keys again, so they are wiped.
    private func finish() {
        done = true
        master.wipe()
        recoveryKey.wipe()
    }

    private static func sameWrap(_ lhs: String?, _ rhs: String?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): true
        case (let left?, let right?): sameStoredString(left, right)
        default: false
        }
    }
}

/// Unlocking with a recovery key (`recoveryUnlock` in `src/services/recoveryKit.ts`).
///
/// A recovery-key unlock does not hand out keys. It returns a `PendingRecovery`, and the
/// only way from that to the account's keys is `setPassphrase`, after the new wrap is
/// stored and read back. No note is decrypted in between.
public enum RecoveryUnlock {
    public enum Outcome: Sendable {
        /// The key opened the vault and passed the vault key check. Set a new passphrase.
        case opened(PendingRecovery)
        /// Not a recovery key: the wrong length or characters. Nothing was read.
        case invalidKey
        /// A well-formed key that does not open this vault.
        case wrongKey
        /// The account has no recovery key to open, or is not set up.
        case unavailable
    }

    /// `cached` is the metadata this client already holds. The server's current vault is
    /// preferred, because a key made on another device since sign-in is only there. The
    /// cached vault is used when the server cannot be read or holds no valid vault.
    /// This does not write.
    public static func unlock(
        recoveryKeyText: String,
        cached: AccountMetadata,
        reader: some AccountMetadataReader
    ) async throws -> Outcome {
        try await unlock(recoveryKeyText: recoveryKeyText, cached: cached, reader: reader, random: .system)
    }

    static func unlock(
        recoveryKeyText: String,
        cached: AccountMetadata,
        reader: some AccountMetadataReader,
        random: VaultRandom
    ) async throws -> Outcome {
        guard let recoveryKey = RecoveryKey(text: recoveryKeyText) else { return .invalidKey }
        guard let storedSalt = cached.metadata["encryption_salt"], storedSalt.isTruthy else { return .unavailable }
        guard let saltText = storedSalt.stringValue, let legacySalt = Base64.decode(saltText) else {
            throw PassphraseUnlock.Failure.invalidSalt
        }
        let userId = cached.userId

        var vault: VaultMetadata?
        do {
            vault = try await FreshVault.read(from: reader, userId: userId).vault
        } catch VaultProcedureError.accountChanged {
            throw VaultProcedureError.accountChanged
        } catch {
            if case .valid(let local) = VaultMetadata.read(cached.metadata["vault"]) { vault = local }
        }
        guard let vault, vault.recoveryWrap != nil else { return .unavailable }
        guard let master = VaultBuilder.openVault(recoveryKey: recoveryKey, vault: vault, userId: userId) else {
            return .wrongKey
        }
        return .opened(PendingRecovery(master: master, base: vault, userId: userId, legacySalt: legacySalt, random: random))
    }
}

/// Keys opened with a recovery key and held back until a new passphrase is saved
/// (`RecoveryReset` on the web).
///
/// The keys are private to this type. Nothing outside it can read a note with them
/// until `setPassphrase` returns them.
public actor PendingRecovery {
    // Internal, not private, so the key-memory tests can show `discard()` wipes it.
    let master: MasterKey
    private let userId: LowercaseUUID
    private let legacySalt: Data
    private let random: VaultRandom
    /// The vault the next write is computed from.
    private var base: VaultMetadata
    /// Passphrase wraps this recovery wrote, so a write that landed and was reported as
    /// an error is recognised on the retry.
    private var ownWraps: Set<String> = []
    private var discarded = false

    init(master: MasterKey, base: VaultMetadata, userId: LowercaseUUID, legacySalt: Data, random: VaultRandom) {
        self.master = master
        self.base = base
        self.userId = userId
        self.legacySalt = legacySalt
        self.random = random
    }

    /// Re-wraps `K` under a new passphrase (design §2.1) and returns the account's keys
    /// once the server holds the new wrap. The keys returned are the caller's own copy.
    ///
    /// One write: the new wrap, `wrapVersion` and `keyCheckVersion` each up by one, the
    /// stored recovery wrap carried over untouched, and the legacy key check retired.
    /// Stops with `changedElsewhere` when another device changed the passphrase; the
    /// caller then drops this recovery and asks the user to unlock again.
    ///
    /// Refuses a passphrase that fails the policy. Runs Argon2id once, or twice on a
    /// retry after a write that landed unconfirmed.
    public func setPassphrase(_ passphrase: String, store: some AccountMetadataStore) async throws -> MasterKey {
        guard !discarded else { throw VaultProcedureError.discarded }
        if let violation = PassphrasePolicy.validate(passphrase) { throw violation }
        let bytes = PassphraseBytes(passphrase)
        defer { bytes.wipe() }

        // Read before deriving, so another device's change is caught before Argon2id.
        var fresh = try await FreshVault.read(from: store, userId: userId)
        // `discard` wipes the keys, so check before using them.
        guard !discarded else { throw VaultProcedureError.discarded }
        if !sameStoredString(fresh.vault.wrappedKey, base.wrappedKey) {
            guard ownWraps.contains(fresh.vault.wrappedKey) else { throw VaultProcedureError.changedElsewhere }
            base = fresh.vault
            // An earlier write of ours landed and only its confirmation was lost. If
            // this passphrase opens it, the work is done: do not wrap a second time.
            if
                let opened = try VaultBuilder.unlockVault(passphrase: bytes, vault: fresh.vault, userId: userId),
                opened.sameKey(as: master)
            {
                guard !discarded else { throw VaultProcedureError.discarded }
                return try master.copy()
            }
        }

        let rewrapped = try VaultBuilder.rewrappedVault(
            passphrase: bytes,
            master: master,
            vault: base,
            legacySalt: legacySalt,
            userId: userId,
            random: random
        )

        // Read again as late as possible: Argon2id ran above, and the write follows.
        fresh = try await FreshVault.read(from: store, userId: userId)
        guard sameStoredString(fresh.vault.wrappedKey, base.wrappedKey) else { throw VaultProcedureError.changedElsewhere }
        guard !discarded else { throw VaultProcedureError.discarded }

        ownWraps.insert(rewrapped.vault.wrappedKey)
        try await store.writeMetadata(PendingRecovery.patch(raw: fresh.raw, rewrapped: rewrapped))

        let after = try await FreshVault.read(from: store, userId: userId)
        guard sameStoredString(after.vault.wrappedKey, rewrapped.vault.wrappedKey) else {
            throw VaultProcedureError.notPersisted
        }
        base = after.vault
        // Closed while the write was in flight. The new passphrase is saved; unlock
        // with it.
        guard !discarded else { throw VaultProcedureError.discarded }
        return try master.copy()
    }

    /// Closes this recovery and wipes its copy of `K`. A later `setPassphrase` throws
    /// and returns no keys.
    public func discard() {
        discarded = true
        master.wipe()
    }

    /// The re-wrap write: `{ vault: { ...raw, ...next }, ...retiredLegacyKeyCheck }`.
    ///
    /// `next` has no `recoveryWrap`, so the stored one stays exactly as it is, and so
    /// does every field this build does not know.
    static func patch(raw: [String: JSONValue], rewrapped: VaultBuilder.Rewrapped) -> [String: JSONValue] {
        var vault = raw
        for (key, value) in rewrapped.vault.jsonFields {
            vault[key] = value
        }
        var patch = rewrapped.retiredLegacyKeyCheck.jsonFields
        patch["vault"] = .object(vault)
        return patch
    }
}
