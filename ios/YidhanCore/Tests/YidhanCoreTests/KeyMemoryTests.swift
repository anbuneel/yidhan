import CryptoKit
import Foundation
import Testing
@testable import YidhanCore

/// Key memory (milestone 165: "keys held in a reference type over raw memory, zeroed on
/// lock, sign-out and `deinit`"). Every test here is a place a key must not work: after
/// a wipe, after `discard()`, after the last reference goes.
@Suite("Key memory: where it should not fire")
struct KeyMemoryTests {
    let vectors = Fixtures.web.vault
    static let userId = uuid("0a0b0c0d-1111-4222-8333-444455556666")
    static let setupPassphrase = "fake swift setup passphrase 08"
    static let newPassphrase = "Fake swift recovery passphrase 09"

    // MARK: The buffer

    @Test func wipedBytesReadAsZeroAndEveryReadThrows() throws {
        let bytes = SecureBytes(copying: [UInt8](repeating: 0xA5, count: 64))
        #expect(bytes.rawContentsForTesting().allSatisfy { $0 == 0xA5 })
        bytes.wipe()
        #expect(bytes.isWiped)
        #expect(bytes.rawContentsForTesting().allSatisfy { $0 == 0 })
        #expect(throws: KeyMemoryError.wiped) { try bytes.withBytes { _ in () } }
        #expect(throws: KeyMemoryError.wiped) { try bytes.copy() }
        // A wiped buffer equals nothing, itself included.
        #expect(!bytes.constantTimeEquals(bytes))
        #expect(!bytes.constantTimeEquals(SecureBytes(zeroedCount: 64)))
        bytes.wipe()
    }

    /// Two tasks that compare the same two keys from opposite sides must not
    /// deadlock. Each comparison holds both buffers' locks at once, so they have to
    /// be taken in one fixed order.
    @Test func comparingTwoKeysFromBothSidesAtOnceDoesNotDeadlock() throws {
        let first = SecureBytes(copying: [UInt8](repeating: 7, count: 64))
        let second = try first.copy()
        let group = DispatchGroup()
        let mismatches = ManagedAtomicCounter()
        for (left, right) in [(first, second), (second, first)] {
            group.enter()
            Thread.detachNewThread {
                for _ in 0..<20_000 where !left.constantTimeEquals(right) {
                    mismatches.increment()
                }
                group.leave()
            }
        }
        #expect(group.wait(timeout: .now() + 20) == .success, "the comparisons deadlocked")
        #expect(mismatches.value == 0)
    }

    @Test func deinitWipesTheBufferBeforeFreeingIt() {
        let seen = Observed()
        do {
            let bytes = SecureBytes(copying: [UInt8](repeating: 0x5A, count: 32))
            bytes.deinitObserverForTesting = { seen.record(Array($0)) }
            #expect(bytes.rawContentsForTesting().allSatisfy { $0 == 0x5A })
        }
        let contents = seen.value
        #expect(contents?.count == 32)
        #expect(contents?.allSatisfy { $0 == 0 } == true)
    }

    @Test func droppingAMasterKeyWipesIt() throws {
        let seen = Observed()
        do {
            let key = try MasterKey(bytes: Data(repeating: 0x33, count: 64))
            key.storage.deinitObserverForTesting = { seen.record(Array($0)) }
            #expect(try key.encryptionKey.bytes == Data(repeating: 0x33, count: 32))
        }
        #expect(seen.value == [UInt8](repeating: 0, count: 64))
    }

    @Test func droppingARecoveryKeyWipesIt() throws {
        let seen = Observed()
        do {
            let key = try #require(RecoveryKey(bytes: Data(repeating: 0x44, count: 32)))
            key.storage.deinitObserverForTesting = { seen.record(Array($0)) }
            let copy = key
            #expect(!copy.text.isEmpty)
        }
        #expect(seen.value == [UInt8](repeating: 0, count: 32))
    }

    @Test func passphraseBytesAreTheExactUTF8AndWipe() throws {
        let decomposed = PassphraseBytes("cafe\u{301} fake")
        let storage = try #require(decomposed.storage)
        #expect(storage.rawContentsForTesting() == Array("cafe\u{301} fake".utf8))
        decomposed.wipe()
        #expect(storage.rawContentsForTesting().allSatisfy { $0 == 0 })
        #expect(PassphraseBytes("").storage == nil)
        #expect(throws: Argon2Error.emptyPassphrase) {
            try Argon2id.derive(passphrase: PassphraseBytes(""), salt: Data(count: 16), outputByteCount: 32)
        }
        // A wiped passphrase derives nothing.
        #expect(throws: KeyMemoryError.wiped) {
            try Argon2id.derive(passphrase: decomposed, salt: Data(count: 16), outputByteCount: 32)
        }
    }

    // MARK: A wiped master key

    @Test func wipedKeyNeverDecryptsANoteNorVerifiesAKeyCheck() throws {
        let web = Fixtures.web
        let keys = web.notes.masterKey
        let note = web.notes.note(named: "slashes")
        let fields = StoredNoteFields(
            title: "", content: "", encryptedPayload: note.ciphertext, encryptionIv: note.iv,
            encryptionVersion: 1, contentHash: note.contentHash
        )
        // Before the wipe the same calls open the note.
        #expect(try NoteCipher.read(fields, noteId: uuid(note.noteId), userId: uuid(note.userId), keys: keys).decryptionFailed == false)
        _ = try NoteCipher.decrypt(ciphertext: note.ciphertext, iv: note.iv, noteId: uuid(note.noteId), userId: uuid(note.userId), keys: keys)

        let migrated = vectors.account("migrated")
        let vault = try #require(VaultMetadata.read(migrated.metadata["vault"]).vault)
        let vaultKeys = migrated.masterKey
        let checkArguments = (vault.keyCheck, vault.keyCheckIv, uuid(migrated.userId))
        #expect(KeyCheck.verify(keys: vaultKeys, keyCheck: checkArguments.0, keyCheckIv: checkArguments.1, userId: checkArguments.2, format: .v2))
        #expect(StoredKeyCheck.select(from: migrated.metadata).verifies(vaultKeys, userId: checkArguments.2))

        keys.wipe()
        vaultKeys.wipe()

        #expect(keys.isWiped)
        #expect(keys.bytes == Data(count: 64))
        #expect(throws: KeyMemoryError.wiped) { try keys.encryptionKey }
        #expect(throws: KeyMemoryError.wiped) { try keys.hashKey }
        #expect(try NoteCipher.read(fields, noteId: uuid(note.noteId), userId: uuid(note.userId), keys: keys) == .locked)
        #expect(throws: NoteCipher.Failure.didNotDecrypt) {
            try NoteCipher.decrypt(ciphertext: note.ciphertext, iv: note.iv, noteId: uuid(note.noteId), userId: uuid(note.userId), keys: keys)
        }
        #expect(!KeyCheck.verify(keys: vaultKeys, keyCheck: checkArguments.0, keyCheckIv: checkArguments.1, userId: checkArguments.2, format: .v2))
        #expect(!StoredKeyCheck.select(from: migrated.metadata).verifies(vaultKeys, userId: checkArguments.2))
        #expect(!VaultBuilder.masterVerifiesVault(vaultKeys, vault: vault, userId: checkArguments.2))
    }

    @Test func wipedKeyEncryptsNothingAndWrapsNothing() throws {
        let keys = try MasterKey(bytes: Data(repeating: 7, count: 64))
        keys.wipe()
        let note = try ValidatedNote(title: "Fake", content: "<p>fake</p>")
        #expect(throws: KeyMemoryError.wiped) { try NoteCipher.encrypt(note, noteId: Self.userId, userId: Self.userId, keys: keys) }
        #expect(throws: KeyMemoryError.wiped) { try KeyCheck.create(keys: keys, userId: Self.userId) }
        #expect(throws: KeyMemoryError.wiped) {
            try VaultWrap.wrap(keys, kek: SymmetricKey(size: .bits256), userId: Self.userId, wrapVersion: 1)
        }
        let recoveryKey = RecoveryKey.generate()
        #expect(throws: KeyMemoryError.wiped) {
            try RecoveryWrap.wrap(keys, recoveryKey: recoveryKey, userId: Self.userId, recoveryVersion: 1, now: Date(), random: .system)
        }
        #expect(throws: KeyMemoryError.wiped) { try keys.copy() }
    }

    @Test func plaintextRowStillThrowsUnderAWipedKey() throws {
        // A wiped key turns an encrypted row into the locked card, never a plaintext row
        // into one: that is still a data incident.
        let keys = try MasterKey(bytes: Data(repeating: 9, count: 64))
        keys.wipe()
        let plain = StoredNoteFields(title: "Visible", content: "<p>visible</p>", encryptedPayload: nil, encryptionIv: nil, encryptionVersion: nil, contentHash: nil)
        #expect(throws: PlaintextNoteError.self) { try NoteCipher.read(plain, noteId: Self.userId, userId: Self.userId, keys: keys) }
    }

    @Test func wipedRecoveryKeyShowsNoTextAndOpensNothing() throws {
        let key = RecoveryKey.generate()
        let master = try MasterKey(bytes: Data(repeating: 3, count: 64))
        let wrap = try RecoveryWrap.wrap(master, recoveryKey: key, userId: Self.userId, recoveryVersion: 1, now: Date(), random: .system)
        #expect(RecoveryWrap.unwrap(wrap, recoveryKey: key, userId: Self.userId)?.sameKey(as: master) == true)
        let text = key.text
        key.wipe()
        #expect(key.text.isEmpty)
        #expect(key.bytes == Data(count: 32))
        #expect(RecoveryWrap.unwrap(wrap, recoveryKey: key, userId: Self.userId) == nil)
        // The text the user wrote down still parses to a working key of its own.
        let retyped = try #require(RecoveryKey(text: text))
        #expect(RecoveryWrap.unwrap(wrap, recoveryKey: retyped, userId: Self.userId)?.sameKey(as: master) == true)
    }

    // MARK: Holders

    @Test func unlockTicketsHoldTheirOwnCopiesAndWipe() async throws {
        let unmigrated = vectors.account("unmigrated-v1-key-check")
        let unlocked = try #require(try PassphraseUnlock.unlock(passphrase: unmigrated.rightPassphrase, account: unmigrated.account).unlocked)
        let migration = try #require(unlocked.followUp.migration)
        let upgrade = try #require(unlocked.followUp.legacyKeyCheckUpgrade)
        #expect(migration.master !== unlocked.keys)
        #expect(upgrade.keys !== unlocked.keys)
        #expect(migration.master.sameKey(as: unlocked.keys))

        unlocked.followUp.wipe()
        #expect(migration.master.bytes == Data(count: 64))
        #expect(upgrade.keys.bytes == Data(count: 64))
        // The unlocked keys are untouched.
        #expect(!unlocked.keys.isWiped)
        #expect(unlocked.keys.bytes == unmigrated.masterKey.bytes)

        let store = unmigrated.store
        await #expect(throws: KeyMemoryError.wiped) {
            try await VaultMigration.migrate(migration, passphrase: unmigrated.rightPassphrase, store: store)
        }
        await #expect(throws: KeyMemoryError.wiped) { try await LegacyKeyCheckUpgrade.upgrade(upgrade, store: store) }
        #expect(store.writes.isEmpty)
        #expect(store.readCount == 0)
    }

    /// A lock that lands while the migration waits on its read stops the write.
    @Test func migrationWipedDuringItsReadWritesNothing() async throws {
        let unmigrated = vectors.account("unmigrated")
        let unlocked = try #require(try PassphraseUnlock.unlock(passphrase: unmigrated.rightPassphrase, account: unmigrated.account).unlocked)
        let migration = try #require(unlocked.followUp.migration)
        let store = unmigrated.store
        store.beforeRead { _, _, _ in migration.wipe() }
        await #expect(throws: KeyMemoryError.wiped) {
            try await VaultMigration.migrate(migration, passphrase: unmigrated.rightPassphrase, store: store)
        }
        #expect(store.readCount == 1)
        #expect(store.writes.isEmpty)
    }

    @Test func wipingTheUnlockedKeysLeavesTicketsWhole() throws {
        let unmigrated = vectors.account("unmigrated")
        let unlocked = try #require(try PassphraseUnlock.unlock(passphrase: unmigrated.rightPassphrase, account: unmigrated.account).unlocked)
        let migration = try #require(unlocked.followUp.migration)
        unlocked.keys.wipe()
        #expect(!migration.master.isWiped)
        #expect(migration.master.bytes == unmigrated.masterKey.bytes)
    }

    @Test func accountSetupDiscardWipesItsCopies() async throws {
        let setup = try AccountSetup.prepare(passphrase: Self.setupPassphrase, userId: Self.userId)
        let master = await setup.built.master
        let recoveryKey = try #require(await setup.recoveryKey)
        #expect(master.bytes != Data(count: 64))
        #expect(await !setup.recoveryKeyText.isEmpty)

        await setup.discard()
        #expect(master.bytes == Data(count: 64))
        #expect(recoveryKey.bytes == Data(count: 32))
        #expect(await setup.recoveryKeyText.isEmpty)
        let store = FakeAccountStore(userId: Self.userId, metadata: [:])
        await #expect(throws: VaultProcedureError.discarded) { try await setup.commit(store: store) }
        #expect(store.writes.isEmpty)
    }

    @Test func accountSetupHandsOutCopies() async throws {
        let store = FakeAccountStore(userId: Self.userId, metadata: [:])
        let setup = try AccountSetup.prepare(passphrase: Self.setupPassphrase, userId: Self.userId)
        let first = try await setup.commit(store: store)
        first.wipe()
        // The setup's own key and a second answer are untouched by the caller's wipe.
        #expect(await !setup.built.master.isWiped)
        let second = try await setup.commit(store: store)
        #expect(second !== first)
        #expect(!second.isWiped)
        #expect(store.writes.count == 1)
    }

    @Test func recoveryKitDiscardWipesItsCopiesAndNotTheCallers() async throws {
        let migrated = vectors.account("migrated")
        let store = migrated.store
        let keys = migrated.masterKey
        let kit = try await RecoveryKit.prepare(keys: keys, userId: uuid(migrated.userId), reader: ReadOnlyView(store: store))
        let kitMaster = await kit.master
        let kitRecoveryKey = await kit.recoveryKey
        #expect(kitMaster !== keys)

        await kit.discard()
        #expect(kitMaster.bytes == Data(count: 64))
        #expect(kitRecoveryKey.bytes == Data(count: 32))
        #expect(!keys.isWiped)
        await #expect(throws: VaultProcedureError.discarded) { try await kit.commit(store: store) }
        #expect(store.writes.isEmpty)
    }

    @Test func recoveryKitWipesItsCopiesOnceCommitted() async throws {
        let migrated = vectors.account("migrated")
        let store = migrated.store
        let kit = try await RecoveryKit.prepare(keys: migrated.masterKey, userId: uuid(migrated.userId), reader: ReadOnlyView(store: store))
        try await kit.commit(store: store)
        #expect(store.writes.count == 1)
        #expect(await kit.master.isWiped)
        #expect(await kit.recoveryKey.isWiped)
    }

    @Test func recoveryKitRefusesAWipedKey() async throws {
        let migrated = vectors.account("migrated")
        let store = migrated.store
        let keys = migrated.masterKey
        keys.wipe()
        await #expect(throws: KeyMemoryError.wiped) {
            try await RecoveryKit.prepare(keys: keys, userId: uuid(migrated.userId), reader: ReadOnlyView(store: store))
        }
        #expect(store.readCount == 0)
    }

    /// A wipe while the fresh read is in flight is reported as a wiped key, not as
    /// keys that do not match the vault.
    @Test func recoveryKitKeyWipedDuringItsReadIsReportedAsWiped() async throws {
        let migrated = vectors.account("migrated")
        let store = migrated.store
        let keys = migrated.masterKey
        store.beforeRead { _, _, _ in keys.wipe() }
        await #expect(throws: KeyMemoryError.wiped) {
            try await RecoveryKit.prepare(keys: keys, userId: uuid(migrated.userId), reader: ReadOnlyView(store: store))
        }
        #expect(store.writes.isEmpty)
    }

    @Test func pendingRecoveryDiscardWipesItsCopy() async throws {
        let store = FakeAccountStore(userId: Self.userId, metadata: [:])
        let setup = try AccountSetup.prepare(passphrase: Self.setupPassphrase, userId: Self.userId)
        let recoveryKeyText = await setup.recoveryKeyText
        _ = try await setup.commit(store: store)
        let account = AccountMetadata(userId: Self.userId, metadata: store.metadata)
        guard case .opened(let pending) = try await RecoveryUnlock.unlock(recoveryKeyText: recoveryKeyText, cached: account, reader: store) else {
            Issue.record("the recovery key did not open the vault")
            return
        }
        let master = await pending.master
        #expect(!master.isWiped)

        await pending.discard()
        #expect(master.bytes == Data(count: 64))
        let writesBefore = store.writes.count
        await #expect(throws: VaultProcedureError.discarded) { try await pending.setPassphrase(Self.newPassphrase, store: store) }
        #expect(store.writes.count == writesBefore)
    }

    @Test func pendingRecoveryHandsOutACopy() async throws {
        let store = FakeAccountStore(userId: Self.userId, metadata: [:])
        let setup = try AccountSetup.prepare(passphrase: Self.setupPassphrase, userId: Self.userId)
        let recoveryKeyText = await setup.recoveryKeyText
        let setupKeys = try await setup.commit(store: store)
        let account = AccountMetadata(userId: Self.userId, metadata: store.metadata)
        guard case .opened(let pending) = try await RecoveryUnlock.unlock(recoveryKeyText: recoveryKeyText, cached: account, reader: store) else {
            Issue.record("the recovery key did not open the vault")
            return
        }
        let keys = try await pending.setPassphrase(Self.newPassphrase, store: store)
        #expect(keys.sameKey(as: setupKeys))
        #expect(await keys !== pending.master)
        keys.wipe()
        #expect(await !pending.master.isWiped)
    }
}

/// What a `deinit` observer saw, across the closure boundary.
private final class Observed: @unchecked Sendable {
    private let lock = NSLock()
    private var contents: [UInt8]?

    func record(_ bytes: [UInt8]) {
        lock.withLock { contents = bytes }
    }

    var value: [UInt8]? { lock.withLock { contents } }
}

/// A counter two threads can bump.
private final class ManagedAtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}
