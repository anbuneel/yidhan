import CryptoKit
import Foundation
import Testing
@testable import YidhanCore

/// The write procedures against the fake store: what each does when it works, and what
/// it does when another device, a lost response or a changed session gets in the way.
@Suite("Vault procedures")
struct VaultProcedureTests {
    let vectors = Fixtures.web.vault
    static let userId = uuid("0a0b0c0d-1111-4222-8333-444455556666")
    static let otherUser = uuid("0a0b0c0d-1111-4222-8333-44445555ffff")
    static let setupPassphrase = "fake swift setup passphrase 08"

    // MARK: Setup

    @Test func setupWritesOnceAndTheAccountThenUnlocks() async throws {
        let store = FakeAccountStore(userId: Self.userId, metadata: ["some_future_field": .bool(true)])
        let setup = try AccountSetup.prepare(passphrase: Self.setupPassphrase, userId: Self.userId)
        let recoveryKeyText = await setup.recoveryKeyText
        #expect(store.readCount == 0)
        #expect(await !setup.hasSentWrite)

        let keys = try await setup.commit(store: store)
        #expect(store.writes.count == 1)
        #expect(await setup.hasSentWrite)
        #expect(store.metadata["some_future_field"] == .bool(true))
        #expect(store.metadata["encryption_version"] == .integer(1))

        // The passphrase opens the vault to the same keys. There is nothing to migrate
        // and a recovery key exists, so none is offered.
        let account = AccountMetadata(userId: Self.userId, metadata: store.metadata)
        let unlocked = try #require(try PassphraseUnlock.unlock(passphrase: Self.setupPassphrase, account: account).unlocked)
        #expect(unlocked.keys.bytes == keys.bytes)
        #expect(unlocked.path == .vault)
        #expect(unlocked.followUp.migration == nil)
        #expect(unlocked.followUp.legacyKeyCheckUpgrade == nil)
        #expect(!unlocked.followUp.offerRecoveryKey)

        // K is random, never derived: the legacy derivation gives other bytes, and the
        // legacy key check is a retired one.
        let salt = try storedSalt(store.metadata)
        #expect(salt.count == 16)
        #expect(try KeyDerivation.legacyMasterKey(passphrase: Self.setupPassphrase, salt: salt).bytes != keys.bytes)
        var legacyOnly = store.metadata
        legacyOnly.removeValue(forKey: "vault")
        let legacyCheck = StoredKeyCheck.select(from: legacyOnly)
        #expect(legacyCheck.source == .legacy)
        #expect(!legacyCheck.verifies(keys, userId: Self.userId))
        let vault = try #require(VaultMetadata.read(store.metadata["vault"]).vault)
        #expect(vault.kekSalt != store.metadata["encryption_salt"]?.stringValue)

        // The recovery key shown is the one that opens it.
        #expect(try await RecoveryUnlock.unlock(recoveryKeyText: recoveryKeyText, cached: account, reader: store).name == "opened")

        // A second commit is the same answer, not a second write.
        #expect(try await setup.commit(store: store).bytes == keys.bytes)
        #expect(store.writes.count == 1)
    }

    @Test func twoSetupsShareNothing() async throws {
        let first = try AccountSetup.prepare(passphrase: Self.setupPassphrase, userId: Self.userId)
        let second = try AccountSetup.prepare(passphrase: Self.setupPassphrase, userId: Self.userId)
        let firstStore = FakeAccountStore(userId: Self.userId, metadata: [:])
        let secondStore = FakeAccountStore(userId: Self.userId, metadata: [:])
        let firstKeys = try await first.commit(store: firstStore)
        let secondKeys = try await second.commit(store: secondStore)
        #expect(firstKeys.bytes != secondKeys.bytes)
        #expect(await first.recoveryKeyText != second.recoveryKeyText)
        for field in ["encryption_salt", "encryption_key_check", "encryption_key_check_iv"] {
            #expect(firstStore.metadata[field] != secondStore.metadata[field], "\(field)")
        }
        let firstVault = vaultObject(firstStore.metadata)
        let secondVault = vaultObject(secondStore.metadata)
        for field in ["kekSalt", "wrappedKey", "wrapIv", "keyCheck", "keyCheckIv", "recoveryWrap"] {
            #expect(firstVault[field] != secondVault[field], "\(field)")
        }
    }

    @Test func setupStopsWhenAnotherDeviceFinishedFirst() async throws {
        let setup = try AccountSetup.prepare(passphrase: Self.setupPassphrase, userId: Self.userId)

        // Any of the web's set-up accounts: the salt is there.
        for name in ["new-account", "unmigrated", "migrated"] {
            let store = vectors.account(name).store
            await #expect(throws: VaultProcedureError.alreadySetUp, "\(name)") {
                try await setup.commit(store: store)
            }
            #expect(store.writes.isEmpty, "\(name)")
            #expect(store.metadata == vectors.account(name).metadata)
        }

        // A valid vault with no salt beside it is still somebody's vault.
        var vaultOnly = vectors.account("migrated").metadata
        vaultOnly.removeValue(forKey: "encryption_salt")
        let store = FakeAccountStore(userId: Self.userId, metadata: vaultOnly)
        await #expect(throws: VaultProcedureError.alreadySetUp) {
            try await setup.commit(store: store)
        }
        #expect(store.writes.isEmpty)

        // Another account signed in.
        let other = FakeAccountStore(userId: Self.otherUser, metadata: [:])
        await #expect(throws: VaultProcedureError.accountChanged) {
            try await setup.commit(store: other)
        }
        #expect(other.writes.isEmpty)
        #expect(await !setup.hasSentWrite)
    }

    @Test func setupRetriesAfterALostResponseWithoutASecondWrite() async throws {
        let store = FakeAccountStore(userId: Self.userId, metadata: [:])
        let setup = try AccountSetup.prepare(passphrase: Self.setupPassphrase, userId: Self.userId)
        let recoveryKeyText = await setup.recoveryKeyText

        store.script(writes: .applyThenFail)
        await #expect(throws: FakeStoreError.self) {
            try await setup.commit(store: store)
        }
        #expect(store.writes.count == 1)
        #expect(store.metadata["encryption_salt"] != nil, "the write landed")

        // The server may hold the first key's wrap. It is retried, never replaced.
        await #expect(throws: VaultProcedureError.writeAlreadySent) {
            try await setup.newRecoveryKey()
        }
        #expect(await setup.recoveryKeyText == recoveryKeyText)

        // The retry recognises its own setup and sends nothing.
        let keys = try await setup.commit(store: store)
        #expect(store.writes.count == 1)
        #expect(try PassphraseUnlock.unlock(passphrase: Self.setupPassphrase, account: AccountMetadata(userId: Self.userId, metadata: store.metadata)).unlocked?.keys.bytes == keys.bytes)
    }

    @Test func setupRetriesAfterARefusedWriteWithTheSameWraps() async throws {
        let store = FakeAccountStore(userId: Self.userId, metadata: [:])
        let setup = try AccountSetup.prepare(passphrase: Self.setupPassphrase, userId: Self.userId)

        store.script(writes: .fail)
        await #expect(throws: FakeStoreError.self) {
            try await setup.commit(store: store)
        }
        #expect(store.metadata.isEmpty)

        _ = try await setup.commit(store: store)
        #expect(store.writes.count == 2)
        #expect(store.writes[0] == store.writes[1], "the retry writes exactly what the first attempt wrote")
    }

    @Test func setupThatDoesNotReadBackHandsOutNoKeys() async throws {
        let store = FakeAccountStore(userId: Self.userId, metadata: [:])
        let setup = try AccountSetup.prepare(passphrase: Self.setupPassphrase, userId: Self.userId)
        // The write is accepted, and the read after it shows an account that is not set up.
        store.beforeRead { number, metadata, _ in
            if number == 2 { metadata = [:] }
        }
        await #expect(throws: VaultProcedureError.notPersisted) {
            try await setup.commit(store: store)
        }
        #expect(store.writes.count == 1)
    }

    @Test func aNewRecoveryKeyReplacesTheOneOnScreen() async throws {
        let store = FakeAccountStore(userId: Self.userId, metadata: [:])
        let setup = try AccountSetup.prepare(passphrase: Self.setupPassphrase, userId: Self.userId)
        let first = await setup.recoveryKeyText
        let second = try await setup.newRecoveryKey()
        #expect(first != second)
        #expect(await setup.recoveryKeyText == second)

        _ = try await setup.commit(store: store)
        let account = AccountMetadata(userId: Self.userId, metadata: store.metadata)
        #expect(try await RecoveryUnlock.unlock(recoveryKeyText: second, cached: account, reader: store).name == "opened")
        #expect(try await RecoveryUnlock.unlock(recoveryKeyText: first, cached: account, reader: store).name == "wrongKey")

        await #expect(throws: VaultProcedureError.alreadySetUp) {
            try await setup.newRecoveryKey()
        }
    }

    // MARK: Setup without a recovery key

    /// The service refuses it itself: the server cannot tell which passphrase it was.
    @Test(arguments: [
        setupPassphrase, "onlylowercaseletters one", "maple-orbit-velvet", "aaaa-bbbb-cccc-dddd-eeee-ffff",
    ])
    func aPassphraseTheAppDidNotSuggestNeedsARecoveryKey(passphrase: String) {
        #expect(throws: VaultProcedureError.notSuggested) {
            try AccountSetup.prepare(passphrase: passphrase, userId: Self.userId, suggested: true)
        }
    }

    @Test func aSuggestedPassphraseWithOneWordChangedIsNotASuggestion() throws {
        let suggestion = try #require(PassphraseSuggestion.make())
        #expect(PassphraseSuggestion.isSuggestion(suggestion))
        #expect(!PassphraseSuggestion.isSuggestion(suggestion + "-maple"))
        #expect(!PassphraseSuggestion.isSuggestion(suggestion.uppercased()))
        #expect(!PassphraseSuggestion.isSuggestion(suggestion + " "))
        #expect(!PassphraseSuggestion.isSuggestion(suggestion.replacingOccurrences(of: "-", with: " ")))
        #expect(!PassphraseSuggestion.isSuggestion(""))
    }

    @Test func aSuggestedSetupHasNoRecoveryKeyAndCannotGetOne() async throws {
        let passphrase = try #require(PassphraseSuggestion.make())
        let store = FakeAccountStore(userId: Self.userId, metadata: [:])
        let setup = try AccountSetup.prepare(passphrase: passphrase, userId: Self.userId, suggested: true)
        #expect(await setup.recoveryKeyText.isEmpty)
        await #expect(throws: VaultProcedureError.setUpWithoutRecoveryKey) { try await setup.newRecoveryKey() }
        let keys = try await setup.commit(store: store)
        #expect(!vaultObject(store.metadata).keys.contains("recoveryWrap"))
        let account = AccountMetadata(userId: Self.userId, metadata: store.metadata)
        #expect(RecoveryKeyState(account) == .absent)
        #expect(try PassphraseUnlock.unlock(passphrase: passphrase, account: account).unlocked?.keys.bytes == keys.bytes)
    }

    /// The two words asked for: different, in order, and every pair possible.
    @Test func theTwoPositionsAreDifferentAndEveryPairComesUp() {
        var generator = SystemRandomNumberGenerator()
        var seen: Set<[Int]> = []
        for _ in 0..<2000 {
            let pair = SetupWordCheck.pick { UInt32.random(in: .min ... .max, using: &generator) }
            #expect(pair.count == 2 && pair[0] < pair[1] && pair[0] >= 0 && pair[1] < 6)
            seen.insert(pair)
        }
        #expect(seen.count == 15)
    }

    @Test func discardedSetupWritesNothing() async throws {
        let store = FakeAccountStore(userId: Self.userId, metadata: [:])
        let setup = try AccountSetup.prepare(passphrase: Self.setupPassphrase, userId: Self.userId)
        await setup.discard()
        await #expect(throws: VaultProcedureError.discarded) {
            try await setup.commit(store: store)
        }
        await #expect(throws: VaultProcedureError.discarded) {
            try await setup.newRecoveryKey()
        }
        #expect(store.writes.isEmpty)
        #expect(store.readCount == 0)
    }

    // MARK: Migration

    @Test func migrationStopsWhenTheAccountOrTheVaultChanged() async throws {
        let unmigrated = vectors.account("unmigrated")
        let passphrase = unmigrated.rightPassphrase
        let unlocked = try #require(try PassphraseUnlock.unlock(passphrase: passphrase, account: unmigrated.account).unlocked)
        let ticket = try #require(unlocked.followUp.migration)

        // Another device migrated first.
        let migrated = vectors.account("migrated").store
        #expect(try await VaultMigration.migrate(ticket, passphrase: passphrase, store: migrated) == .vaultAlreadyPresent)
        #expect(migrated.writes.isEmpty)

        // Another account signed in while Argon2id ran.
        let other = FakeAccountStore(userId: Self.otherUser, metadata: [:])
        #expect(try await VaultMigration.migrate(ticket, passphrase: passphrase, store: other) == .accountChanged)
        #expect(other.writes.isEmpty)

        // The write is accepted and does not read back.
        let flaky = unmigrated.store
        let before = unmigrated.metadata
        flaky.beforeRead { number, metadata, _ in
            if number == 2 { metadata = before }
        }
        await #expect(throws: VaultProcedureError.notPersisted) {
            try await VaultMigration.migrate(ticket, passphrase: passphrase, store: flaky)
        }

        // The server refuses the write.
        let refusing = unmigrated.store
        refusing.script(writes: .fail)
        await #expect(throws: FakeStoreError.self) {
            try await VaultMigration.migrate(ticket, passphrase: passphrase, store: refusing)
        }
        #expect(refusing.metadata == unmigrated.metadata)

        // And when nothing is in the way it migrates, and keeps the legacy fields.
        let store = unmigrated.store
        #expect(try await VaultMigration.migrate(ticket, passphrase: passphrase, store: store) == .migrated)
        #expect(store.writes.count == 1)
        for field in ["encryption_salt", "encryption_key_check", "encryption_key_check_iv", "encryption_key_check_version", "some_future_field"] {
            #expect(store.metadata[field] == unmigrated.metadata[field], "\(field)")
        }
        let after = try #require(try PassphraseUnlock.unlock(passphrase: passphrase, account: AccountMetadata(userId: uuid(unmigrated.userId), metadata: store.metadata)).unlocked)
        #expect(after.path == .vault)
        #expect(after.keys.bytes == unlocked.keys.bytes)
        #expect(after.followUp.migration == nil)
        #expect(after.followUp.offerRecoveryKey)
    }

    @Test func migrationWithAnotherPassphraseStillWrapsTheRightKey() async throws {
        // The ticket carries K. The passphrase given to `migrate` only makes the KEK, so
        // a caller that passes a different one gets a vault that opens with that one.
        // The wiring must pass the passphrase the user just unlocked with.
        let unmigrated = vectors.account("unmigrated")
        let ticket = try #require(try PassphraseUnlock.unlock(passphrase: unmigrated.rightPassphrase, account: unmigrated.account).unlocked?.followUp.migration)
        let store = unmigrated.store
        #expect(try await VaultMigration.migrate(ticket, passphrase: "a different fake passphrase", store: store) == .migrated)
        let account = AccountMetadata(userId: uuid(unmigrated.userId), metadata: store.metadata)
        #expect(try PassphraseUnlock.unlock(passphrase: "a different fake passphrase", account: account).unlocked?.keys.bytes == unmigrated.masterKey.bytes)
        // The legacy fields were not retired, so the first passphrase still unlocks
        // through the fallback: the same K either way.
        #expect(try PassphraseUnlock.unlock(passphrase: unmigrated.rightPassphrase, account: account).unlocked?.path == .legacyFallback)
    }

    // MARK: Key-check upgrade

    @Test func keyCheckUpgradeStopsWhenTheStoredCheckChanged() async throws {
        let v1 = vectors.account("unmigrated-v1-key-check")
        let ticket = try #require(try PassphraseUnlock.unlock(passphrase: v1.rightPassphrase, account: v1.account).unlocked?.followUp.legacyKeyCheckUpgrade)

        // A passphrase change on another device retired the legacy key check. Writing a
        // working one back would let the old passphrase unlock again.
        let rewrapped = vectors.account("rewrapped").store
        #expect(try await LegacyKeyCheckUpgrade.upgrade(ticket, store: rewrapped) == .keyCheckChanged)
        #expect(rewrapped.writes.isEmpty)

        // Already upgraded by another device.
        let upgraded = FakeAccountStore(userId: uuid(v1.userId), metadata: vectors.procedure("legacy-key-check-upgrade").after)
        #expect(try await LegacyKeyCheckUpgrade.upgrade(ticket, store: upgraded) == .keyCheckChanged)
        #expect(upgraded.writes.isEmpty)

        // The same bytes, now labelled as a version this build does not know.
        var relabelled = v1.metadata
        relabelled["encryption_key_check_version"] = .integer(3)
        let relabelledStore = FakeAccountStore(userId: uuid(v1.userId), metadata: relabelled)
        #expect(try await LegacyKeyCheckUpgrade.upgrade(ticket, store: relabelledStore) == .keyCheckChanged)
        #expect(relabelledStore.writes.isEmpty)

        let other = FakeAccountStore(userId: Self.otherUser, metadata: v1.metadata)
        #expect(try await LegacyKeyCheckUpgrade.upgrade(ticket, store: other) == .accountChanged)
        #expect(other.writes.isEmpty)

        // A v2 key check gives no ticket to begin with.
        let v2 = vectors.account("unmigrated")
        #expect(try PassphraseUnlock.unlock(passphrase: v2.rightPassphrase, account: v2.account).unlocked?.followUp.legacyKeyCheckUpgrade == nil)
    }

    // MARK: Recovery kit

    @Test func recoveryKitRefusesBeforeAnyKeyIsShown() async throws {
        let migrated = vectors.account("migrated")
        let userId = uuid(migrated.userId)

        // A key exists and the caller did not ask to replace it.
        let withRecovery = vectors.account("migrated-with-recovery-wrap").store
        await #expect(throws: VaultProcedureError.recoveryKeyExists) {
            try await RecoveryKit.prepare(keys: migrated.masterKey, userId: userId, reader: withRecovery)
        }

        // Keys that are not this vault's.
        let foreign = try MasterKey(bytes: SwiftVectors.fakeBytes("foreign-master", 64))
        await #expect(throws: VaultProcedureError.keysDoNotVerify) {
            try await RecoveryKit.prepare(keys: foreign, userId: userId, reader: migrated.store)
        }

        // No vault yet: the migration has not landed.
        await #expect(throws: VaultProcedureError.notReady) {
            try await RecoveryKit.prepare(keys: migrated.masterKey, userId: userId, reader: vectors.account("unmigrated").store)
        }

        let other = migrated.store
        other.userId = Self.otherUser
        await #expect(throws: VaultProcedureError.accountChanged) {
            try await RecoveryKit.prepare(keys: migrated.masterKey, userId: userId, reader: other)
        }
        #expect(withRecovery.writes.isEmpty)
    }

    @Test func recoveryKitStopsWhenAnotherDeviceChangedTheVault() async throws {
        let migrated = vectors.account("migrated")
        let userId = uuid(migrated.userId)
        let master = migrated.masterKey

        // Another device stored a recovery key between prepare and commit.
        do {
            let store = migrated.store
            let kit = try await RecoveryKit.prepare(keys: master, userId: userId, reader: store)
            store.metadata = vectors.procedure("recovery-kit-first").after
            await #expect(throws: VaultProcedureError.changedElsewhere) {
                try await kit.commit(store: store)
            }
            #expect(store.writes.isEmpty)
        }

        // Asked to replace one key, and another device replaced it first.
        do {
            let store = FakeAccountStore(userId: userId, metadata: vectors.procedure("recovery-kit-first").after)
            let kit = try await RecoveryKit.prepare(keys: master, userId: userId, replacingExisting: true, reader: store)
            store.metadata = vectors.procedure("recovery-kit-replace").after
            await #expect(throws: VaultProcedureError.changedElsewhere) {
                try await kit.commit(store: store)
            }
            #expect(store.writes.isEmpty)
        }

        // Another account signed in.
        do {
            let store = migrated.store
            let kit = try await RecoveryKit.prepare(keys: master, userId: userId, reader: store)
            store.userId = Self.otherUser
            await #expect(throws: VaultProcedureError.accountChanged) {
                try await kit.commit(store: store)
            }
            #expect(store.writes.isEmpty)
        }

        // Put away before it was saved.
        do {
            let store = migrated.store
            let kit = try await RecoveryKit.prepare(keys: master, userId: userId, reader: store)
            await kit.discard()
            await #expect(throws: VaultProcedureError.discarded) {
                try await kit.commit(store: store)
            }
            #expect(store.writes.isEmpty)
        }
    }

    @Test func recoveryKitRetriesAfterALostResponseWithoutASecondWrite() async throws {
        let migrated = vectors.account("migrated")
        let userId = uuid(migrated.userId)
        let store = migrated.store
        let kit = try await RecoveryKit.prepare(keys: migrated.masterKey, userId: userId, reader: store)

        store.script(writes: .applyThenFail)
        await #expect(throws: FakeStoreError.self) {
            try await kit.commit(store: store)
        }
        #expect(store.writes.count == 1)

        try await kit.commit(store: store)
        #expect(store.writes.count == 1, "the retry saw its own wrap and sent nothing")
        let vault = try #require(VaultMetadata.read(store.metadata["vault"]).vault)
        #expect(vault.recoveryWrap?.recoveryVersion == 1)
        let account = AccountMetadata(userId: userId, metadata: store.metadata)
        #expect(try await RecoveryUnlock.unlock(recoveryKeyText: kit.recoveryKeyText, cached: account, reader: store).name == "opened")

        // The vault's own fields did not move.
        let before = try #require(VaultMetadata.read(migrated.metadata["vault"]).vault)
        #expect(vault.wrapVersion == before.wrapVersion)
        #expect(vault.keyCheckVersion == before.keyCheckVersion)
        #expect(vault.wrappedKey == before.wrappedKey)
    }

    /// The first write is slow and lands just before the second, which the store refuses. The
    /// key on screen is the stored one, so it is saved.
    @Test func recoveryKitKnowsItsOwnEarlierWriteLandingLate() async throws {
        let migrated = vectors.account("migrated")
        let userId = uuid(migrated.userId)
        let store = LateStore(migrated.store)
        let kit = try await RecoveryKit.prepare(keys: migrated.masterKey, userId: userId, reader: store)
        await #expect(throws: FakeStoreError.self) { try await kit.commit(store: store) }
        try await kit.commit(store: store)
        #expect(store.base.writes.count == 1)
        let account = AccountMetadata(userId: userId, metadata: store.base.metadata)
        #expect(try await RecoveryUnlock.unlock(recoveryKeyText: kit.recoveryKeyText, cached: account, reader: store).name == "opened")
    }

    @Test func recoveryKitRetriesAfterARefusedWrite() async throws {
        let migrated = vectors.account("migrated")
        let store = migrated.store
        let kit = try await RecoveryKit.prepare(keys: migrated.masterKey, userId: uuid(migrated.userId), reader: store)
        store.script(writes: .fail)
        await #expect(throws: FakeStoreError.self) {
            try await kit.commit(store: store)
        }
        #expect(store.metadata == migrated.metadata)
        try await kit.commit(store: store)
        #expect(store.writes.count == 2)
        #expect(VaultMetadata.read(store.metadata["vault"]).vault?.recoveryWrap?.recoveryVersion == 1)
    }

    // MARK: Recovery unlock

    @Test func recoveryUnlockPrefersTheServersVaultAndFallsBackToTheCachedOne() async throws {
        let first = vectors.procedure("recovery-kit-first")
        let second = vectors.procedure("recovery-kit-replace")
        let userId = uuid(first.userId)
        // This device still holds the metadata from before the key was replaced.
        let stale = AccountMetadata(userId: userId, metadata: first.after)
        let server = FakeAccountStore(userId: userId, metadata: second.after)

        #expect(try await RecoveryUnlock.unlock(recoveryKeyText: second.recoveryKey, cached: stale, reader: server).name == "opened")
        #expect(try await RecoveryUnlock.unlock(recoveryKeyText: first.recoveryKey, cached: stale, reader: server).name == "wrongKey")

        // No network: the cached vault is all there is, so the key it knows opens it.
        // Nothing is released: the re-wrap needs the server.
        let offline = FakeAccountStore(userId: userId, metadata: second.after)
        offline.beforeRead { _, _, _ in throw FakeStoreError(reason: "offline") }
        let outcome = try await RecoveryUnlock.unlock(recoveryKeyText: first.recoveryKey, cached: stale, reader: offline)
        let pending = try #require(outcome.pending)
        await #expect(throws: FakeStoreError.self) {
            try await pending.setPassphrase("Fake swift passphrase 06", store: offline)
        }
        #expect(offline.writes.isEmpty)
    }

    // MARK: The builders' own refusals

    @Test func buildersRefuseAKeyThatIsNotTheAccounts() throws {
        let migrated = vectors.account("migrated")
        let userId = uuid(migrated.userId)
        let vault = try #require(VaultMetadata.read(migrated.metadata["vault"]).vault)
        let salt = try storedSalt(migrated.metadata)
        let foreign = try MasterKey(bytes: SwiftVectors.fakeBytes("foreign-master", 64))
        let zeroes = try MasterKey(bytes: Data(repeating: 0, count: 64))
        let legacyCheck = LegacyKeyCheckFields(
            keyCheck: try #require(migrated.metadata["encryption_key_check"]?.stringValue),
            keyCheckIv: try #require(migrated.metadata["encryption_key_check_iv"]?.stringValue),
            format: .v2
        )

        for wrong in [foreign, zeroes] {
            #expect(throws: VaultBuilder.Failure.masterDoesNotVerifyLegacyKeyCheck) {
                try VaultBuilder.migratedVault(passphrase: "fake vault passphrase 01", master: wrong, legacySalt: salt, userId: userId, legacyKeyCheck: legacyCheck, now: Date(), random: .system)
            }
            #expect(throws: VaultBuilder.Failure.masterDoesNotVerifyVaultKeyCheck) {
                try VaultBuilder.rewrappedVault(passphrase: "Fake new passphrase 05", master: wrong, vault: vault, legacySalt: salt, userId: userId, random: .system)
            }
        }
        // The right key under another user's id does not verify either.
        #expect(throws: VaultBuilder.Failure.masterDoesNotVerifyVaultKeyCheck) {
            try VaultBuilder.rewrappedVault(passphrase: "Fake new passphrase 05", master: migrated.masterKey, vault: vault, legacySalt: salt, userId: Self.otherUser, random: .system)
        }
    }

    @Test func kekSaltIsNeverTheLegacySaltOrTheCurrentOne() throws {
        let migrated = vectors.account("migrated")
        let userId = uuid(migrated.userId)
        let vault = try #require(VaultMetadata.read(migrated.metadata["vault"]).vault)
        let legacySalt = try storedSalt(migrated.metadata)
        let currentKekSalt = try #require(Base64.decode(vault.kekSalt))
        let fresh = SwiftVectors.fakeBytes("fresh-kek-salt", 16)

        // The random source hands out the legacy salt, then the current KEK salt, then a
        // fresh one. Only the third may be used.
        let random = FixedRandomQueue([
            legacySalt, currentKekSalt, fresh,
            SwiftVectors.fakeBytes("wrap-iv", 12), SwiftVectors.fakeBytes("key-check-iv", 12),
            SwiftVectors.fakeBytes("retired-key", 32), SwiftVectors.fakeBytes("retired-iv", 12),
        ])
        let rewrapped = try VaultBuilder.rewrappedVault(passphrase: "Fake new passphrase 05", master: migrated.masterKey, vault: vault, legacySalt: legacySalt, userId: userId, random: random.random)
        #expect(rewrapped.vault.kekSalt == Base64.encode(fresh))
        #expect(random.remaining == 0)

        // A first vault only has the legacy salt to avoid.
        let legacyCheck = LegacyKeyCheckFields(
            keyCheck: try #require(migrated.metadata["encryption_key_check"]?.stringValue),
            keyCheckIv: try #require(migrated.metadata["encryption_key_check_iv"]?.stringValue),
            format: .v2
        )
        let firstRandom = FixedRandomQueue([legacySalt, fresh, SwiftVectors.fakeBytes("wrap-iv", 12), SwiftVectors.fakeBytes("key-check-iv", 12)])
        let first = try VaultBuilder.migratedVault(passphrase: "fake vault passphrase 01", master: migrated.masterKey, legacySalt: legacySalt, userId: userId, legacyKeyCheck: legacyCheck, now: Date(), random: firstRandom.random)
        #expect(first.kekSalt == Base64.encode(fresh))
        #expect(firstRandom.remaining == 0)
    }

    // MARK: Restore paths

    @Test func restorePathsVerifyAgainstTheRightKeyCheck() throws {
        let foreign = try MasterKey(bytes: SwiftVectors.fakeBytes("foreign-master", 64))
        let expected: [(account: String, source: StoredKeyCheck.Source, verifies: Bool)] = [
            ("migrated", .vault, true),
            ("rewrapped", .vault, true),
            ("new-account", .vault, true),
            ("unmigrated", .legacy, true),
            ("unmigrated-v1-key-check", .legacy, true),
            ("malformed-vault-valid-legacy", .legacy, true),
            ("damaged-wrap-valid-legacy", .vault, true),
            // A version this build does not know, a missing check: refuse.
            ("unmigrated-unknown-key-check-version", .legacy, false),
            ("unmigrated-missing-key-check", .legacy, false),
            ("unmigrated-empty-key-check-iv", .legacy, false),
            // A broken vault beside a retired legacy key check: the key has nothing to verify against.
            ("malformed-vault-retired-legacy", .legacy, false),
        ]
        let master = vectors.account("migrated").masterKey
        for entry in expected {
            let account = vectors.account(entry.account)
            let check = StoredKeyCheck.select(from: account.metadata)
            let keys = entry.account == "new-account" ? account.masterKey : master
            #expect(check.source == entry.source, "\(entry.account)")
            #expect(check.verifies(keys, userId: uuid(account.userId)) == entry.verifies, "\(entry.account)")
            #expect(!check.verifies(foreign, userId: uuid(account.userId)), "\(entry.account)")
            // A v1 key check has no user id in it, so it is the one that verifies under any.
            let boundToUser = entry.account != "unmigrated-v1-key-check"
            #expect(check.verifies(keys, userId: Self.otherUser) == (entry.verifies && !boundToUser), "\(entry.account)")
        }
    }

    // MARK: Small parts

    @Test func untypedJSONSurvivesARoundTrip() throws {
        let text = #"{"a":1,"b":1.5,"c":true,"d":false,"e":null,"f":"café 🔑","g":[1,"two",null,{"h":[]}],"i":{},"j":-3,"k":1e300,"l":"","m":0}"#
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        let object = try #require(value.objectValue)
        #expect(object["a"] == .integer(1))
        #expect(object["b"] == .double(1.5))
        // A boolean is not a number, and a number is not a boolean.
        #expect(object["c"] == .bool(true))
        #expect(object["d"] == .bool(false))
        #expect(object["m"] == .integer(0))
        #expect(object["e"] == .null)
        #expect(object["k"] == .double(1e300))
        #expect(object["g"] == .array([.integer(1), .string("two"), .null, .object(["h": .array([])])]))

        let encoded = try JSONEncoder().encode(value)
        #expect(try JSONDecoder().decode(JSONValue.self, from: encoded) == value)

        // The whole vector file, read and written back, is the same JSON.
        let file = try Data(contentsOf: Fixtures.webVectorsURL)
        let whole = try JSONDecoder().decode(JSONValue.self, from: file)
        let again = try JSONDecoder().decode(JSONValue.self, from: try JSONEncoder().encode(whole))
        #expect(whole == again)
    }

    @Test func positiveIntegersAndTruthinessFollowJavaScript() {
        #expect(JSONValue.integer(1).positiveInteger == 1)
        #expect(JSONValue.double(1).positiveInteger == 1)
        #expect(JSONValue.double(7).positiveInteger == 7)
        for notOne: JSONValue in [.integer(0), .integer(-1), .double(1.5), .double(0), .double(-.infinity), .double(.nan), .string("1"), .bool(true), .null, .array([.integer(1)]), .object([:])] {
            #expect(notOne.positiveInteger == nil, "\(notOne)")
        }
        for falsy: JSONValue in [.null, .bool(false), .integer(0), .double(0), .double(.nan), .string("")] {
            #expect(!falsy.isTruthy, "\(falsy)")
        }
        for truthy: JSONValue in [.bool(true), .integer(1), .integer(-1), .double(0.5), .string("0"), .string(" "), .array([]), .object([:])] {
            #expect(truthy.isTruthy, "\(truthy)")
        }
    }

    @Test func timestampsPrintAsToISOStringDoes() {
        #expect(VaultTime.isoString(Date(timeIntervalSince1970: 0)) == "1970-01-01T00:00:00.000Z")
        #expect(VaultTime.isoString(isoDate("2026-03-04T05:06:07.089Z")) == "2026-03-04T05:06:07.089Z")
        #expect(VaultTime.isoString(isoDate("2026-12-31T23:59:59.999Z")) == "2026-12-31T23:59:59.999Z")
        #expect(VaultTime.isoString(isoDate("2024-02-29T12:00:00.000Z")) == "2024-02-29T12:00:00.000Z")
        // Every millisecond of one second, so no binary fraction prints one short.
        let start = isoDate("2026-03-04T05:06:07.000Z").timeIntervalSince1970
        for millisecond in 0..<1000 {
            let digits = String(millisecond)
            let padded = String(repeating: "0", count: 3 - digits.count) + digits
            let date = Date(timeIntervalSince1970: start + Double(millisecond) / 1000)
            #expect(VaultTime.isoString(date) == "2026-03-04T05:06:07.\(padded)Z")
        }
        #expect(VaultTime.isoString(Date(timeIntervalSince1970: -0.5)) == "1969-12-31T23:59:59.500Z")
    }

    @Test func generatedRecoveryKeysAreFreshAndReadBack() {
        var seen = Set<String>()
        for _ in 0..<50 {
            let key = RecoveryKey.generate()
            #expect(key.bytes.count == 32)
            #expect(RecoveryKey(text: key.text)?.bytes == key.bytes)
            #expect(RecoveryKey(text: key.text.lowercased().replacingOccurrences(of: "-", with: " "))?.bytes == key.bytes)
            #expect(RecoveryKey.textsMatch(key.text, key.text.lowercased()))
            seen.insert(key.text)
        }
        #expect(seen.count == 50)
        let one = RecoveryKey.generate().text
        #expect(!RecoveryKey.textsMatch(one, RecoveryKey.generate().text))
        #expect(!RecoveryKey.textsMatch(one, "not a key"))
        #expect(!RecoveryKey.textsMatch("not a key", "not a key"))
        #expect(RecoveryKey(bytes: Data(repeating: 1, count: 31)) == nil)
        #expect(RecoveryKey(bytes: Data(repeating: 1, count: 33)) == nil)
    }
}

/// Loses the first write's answer, applies it just before the second, and refuses that one
/// as the database does when the revision moved.
private final class LateStore: AccountMetadataStore, @unchecked Sendable {
    let base: FakeAccountStore
    private var late: [String: JSONValue]?

    init(_ base: FakeAccountStore) { self.base = base }

    func readAccount() async throws -> AccountMetadata { try await base.readAccount() }

    func writeMetadata(_ patch: [String: JSONValue]) async throws {
        guard let late else {
            self.late = patch
            throw FakeStoreError(reason: "no answer")
        }
        try await base.writeMetadata(late)
        throw VaultProcedureError.changedElsewhere
    }
}
