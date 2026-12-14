import CryptoKit
import Foundation
import Testing
@testable import YidhanCore

/// Where the vault procedures must refuse, or must not write. Each test is a way a
/// plausible build could unlock with the wrong key, lose access to an account, or write
/// over something it cannot read.
///
/// The accounts come from `web-vectors.json`: metadata the web's own procedures wrote.
@Suite("Vault: where it should not fire")
struct VaultShouldNotFireTests {
    let vectors = Fixtures.web.vault

    /// A vault object this build cannot use, in each of the ways it can be unusable.
    static let brokenVaults: [(name: String, vault: JSONValue)] = [
        ("malformed", .object(["version": .integer(1), "wrapVersion": .integer(1)])),
        ("unsupported", .object(["version": .integer(2), "wrapVersion": .integer(1), "sealed": .string("AAAA")])),
        ("not-an-object", .string("vault")),
    ]

    // MARK: Unlocking

    @Test func wrongPassphraseFailsTheKeyCheckAndUnlocksNothing() throws {
        for name in ["unmigrated", "migrated", "new-account"] {
            let account = vectors.account(name)
            let right = account.rightPassphrase
            for wrong in [right + " ", " " + right, right.uppercased(), String(right.dropLast()), "another fake passphrase"] {
                let outcome = try PassphraseUnlock.unlock(passphrase: wrong, account: account.account)
                #expect(outcome.isWrongPassphrase, "\(name): \(wrong)")
                #expect(outcome.unlocked == nil)
            }
            // The right one, so the refusals above are the passphrase's doing.
            let unlocked = try #require(try PassphraseUnlock.unlock(passphrase: right, account: account.account).unlocked)
            #expect(unlocked.keys.bytes == account.masterKey.bytes)
        }
    }

    @Test func emptyPassphraseThrowsAndUnlocksNothing() {
        for name in ["unmigrated", "migrated"] {
            #expect(throws: Argon2Error.emptyPassphrase) {
                try PassphraseUnlock.unlock(passphrase: "", account: vectors.account(name).account)
            }
        }
    }

    @Test func vaultKeyCheckVersionIsACounterNotTheFormat() throws {
        // keyCheckVersion 1 on a first vault, 2 after a passphrase change. Both key
        // checks are format v2. Reading 1 as format v1 would fail every first vault.
        let migrated = vectors.account("migrated")
        let vault = try #require(VaultMetadata.read(migrated.metadata["vault"]).vault)
        #expect(vault.keyCheckVersion == 1)
        #expect(try PassphraseUnlock.unlock(passphrase: migrated.rightPassphrase, account: migrated.account).unlocked?.path == .vault)
        #expect(!KeyCheck.verify(key: try migrated.masterKey.encryptionKey, keyCheck: vault.keyCheck, keyCheckIv: vault.keyCheckIv, userId: uuid(migrated.userId), format: .v1))

        let rewrapped = vectors.account("rewrapped")
        #expect(VaultMetadata.read(rewrapped.metadata["vault"]).vault?.keyCheckVersion == 2)
        #expect(try PassphraseUnlock.unlock(passphrase: rewrapped.rightPassphrase, account: rewrapped.account).unlocked?.path == .vault)

        // Any counter value: the key check itself has not changed, so it still verifies.
        for counter in [3, 7, 1_000_000] {
            let account = AccountMetadata(userId: uuid(migrated.userId), metadata: settingVaultField(migrated.metadata, "keyCheckVersion", to: .integer(counter)))
            #expect(try PassphraseUnlock.unlock(passphrase: migrated.rightPassphrase, account: account).unlocked?.path == .vault, "\(counter)")
        }
    }

    @Test func unknownLegacyKeyCheckVersionRefusesToUnlock() throws {
        let unmigrated = vectors.account("unmigrated")
        for stored: JSONValue in [.integer(3), .integer(0), .string("3"), .string("v2"), .string(" 2"), .bool(true), .double(1.5), .array([.integer(2)])] {
            var metadata = unmigrated.metadata
            metadata["encryption_key_check_version"] = stored
            #expect(throws: PassphraseUnlock.Failure.unsupportedKeyCheckFormat, "\(stored)") {
                try PassphraseUnlock.unlock(passphrase: unmigrated.rightPassphrase, account: AccountMetadata(userId: uuid(unmigrated.userId), metadata: metadata))
            }
        }

        // With a broken vault beside it, the legacy path is still the only path.
        let broken = vectors.account("malformed-vault-unknown-key-check-version")
        #expect(throws: PassphraseUnlock.Failure.unsupportedKeyCheckFormat) {
            try PassphraseUnlock.unlock(passphrase: unmigrated.rightPassphrase, account: broken.account)
        }

        // A vault that opens does not need the legacy fields. One that does not open
        // gets "wrong passphrase", and no key.
        let migrated = vectors.account("migrated-unknown-key-check-version")
        #expect(try PassphraseUnlock.unlock(passphrase: migrated.rightPassphrase, account: migrated.account).unlocked?.path == .vault)
        #expect(try PassphraseUnlock.unlock(passphrase: "fake vault passphrase 02", account: migrated.account).isWrongPassphrase)
    }

    @Test func missingLegacyKeyCheckRefusesToUnlock() {
        let unmigrated = vectors.account("unmigrated")
        for (field, value): (String, JSONValue?) in [
            ("encryption_key_check", nil), ("encryption_key_check", .string("")), ("encryption_key_check", .null),
            ("encryption_key_check", .integer(5)), ("encryption_key_check_iv", nil), ("encryption_key_check_iv", .string("")),
        ] {
            var metadata = unmigrated.metadata
            metadata[field] = value
            #expect(throws: PassphraseUnlock.Failure.incompleteKeyCheck, "\(field)") {
                try PassphraseUnlock.unlock(passphrase: unmigrated.rightPassphrase, account: AccountMetadata(userId: uuid(unmigrated.userId), metadata: metadata))
            }
        }
    }

    @Test func brokenVaultWithAValidLegacyKeyCheckUnlocksAndIsNotReplaced() throws {
        let master = vectors.account("unmigrated").masterKey
        for name in ["malformed-vault-valid-legacy", "unsupported-vault-valid-legacy", "non-object-vault-valid-legacy"] {
            let account = vectors.account(name)
            let unlocked = try #require(try PassphraseUnlock.unlock(passphrase: account.rightPassphrase, account: account.account).unlocked, "\(name)")
            #expect(unlocked.keys.bytes == master.bytes)
            #expect(unlocked.path == .legacy)
            // Permission to unlock is not permission to migrate: no ticket, so nothing
            // can write a vault over the one that is there.
            #expect(unlocked.followUp.migration == nil, "\(name)")
            #expect(!unlocked.followUp.offerRecoveryKey)
        }

        // A well-formed vault whose wrap does not open: the legacy fallback.
        let damaged = vectors.account("damaged-wrap-valid-legacy")
        let unlocked = try #require(try PassphraseUnlock.unlock(passphrase: damaged.rightPassphrase, account: damaged.account).unlocked)
        #expect(unlocked.keys.bytes == master.bytes)
        #expect(unlocked.path == .legacyFallback)
        #expect(unlocked.followUp.migration == nil)
        #expect(!unlocked.followUp.offerRecoveryKey)
        #expect(try PassphraseUnlock.unlock(passphrase: "fake vault passphrase 02", account: damaged.account).isWrongPassphrase)
    }

    @Test func brokenVaultWithARetiredLegacyKeyCheckUnlocksNothing() throws {
        // After a passphrase change the legacy key check is a retired one. Neither the
        // old passphrase nor the new one gets through the legacy path.
        for name in ["damaged-wrap-retired-legacy", "malformed-vault-retired-legacy", "new-account-malformed-vault"] {
            let account = vectors.account(name)
            for attempt in account.attempts {
                #expect(try PassphraseUnlock.unlock(passphrase: attempt.passphrase, account: account.account).isWrongPassphrase, "\(name): \(attempt.passphrase)")
            }
        }
    }

    @Test func accountWithNoSaltUnlocksNothingAndWritesNothing() async throws {
        let passphrase = "fake vault passphrase 01"
        let migrated = vectors.account("migrated")
        var vaultOnly = migrated.metadata
        vaultOnly.removeValue(forKey: "encryption_salt")

        for metadata: [String: JSONValue] in [[:], ["encryption_salt": .null], ["encryption_salt": .string("")], ["some_future_field": .bool(true)], vaultOnly] {
            let store = FakeAccountStore(userId: uuid(migrated.userId), metadata: metadata)
            await #expect(throws: PassphraseUnlock.Failure.notSetUp) {
                try await PassphraseUnlock.unlock(passphrase: passphrase, reader: store)
            }
            #expect(store.writes.isEmpty)
            #expect(store.metadata == metadata)
        }

        // A salt that is not base64, or not a string, is not a salt.
        for salt: JSONValue in [.string("not base64!"), .integer(7), .bool(true), .object([:])] {
            var metadata = migrated.metadata
            metadata["encryption_salt"] = salt
            #expect(throws: PassphraseUnlock.Failure.invalidSalt, "\(salt)") {
                try PassphraseUnlock.unlock(passphrase: passphrase, account: AccountMetadata(userId: uuid(migrated.userId), metadata: metadata))
            }
        }
        // A salt of the wrong length cannot run the legacy derivation.
        var shortSalt = vectors.account("unmigrated").metadata
        shortSalt["encryption_salt"] = .string(Base64.encode(Data(repeating: 1, count: 15)))
        #expect(throws: PassphraseUnlock.Failure.invalidSalt) {
            try PassphraseUnlock.unlock(passphrase: passphrase, account: AccountMetadata(userId: uuid(migrated.userId), metadata: shortSalt))
        }
    }

    @Test func vaultForOneUserDoesNotUnlockUnderAnother() throws {
        let other = uuid("0a0b0c0d-1111-4222-8333-44445555ffff")
        for name in ["migrated", "unmigrated", "new-account", "rewrapped"] {
            let account = vectors.account(name)
            let outcome = try PassphraseUnlock.unlock(passphrase: account.rightPassphrase, account: AccountMetadata(userId: other, metadata: account.metadata))
            #expect(outcome.isWrongPassphrase, "\(name)")
        }
    }

    @Test func uppercaseUserIdDoesNotChangeTheResult() throws {
        for name in ["migrated", "unmigrated"] {
            let account = vectors.account(name)
            let upper = try #require(LowercaseUUID(account.userId.uppercased()))
            let fromUUID = LowercaseUUID(try #require(UUID(uuidString: account.userId)))
            #expect(upper == uuid(account.userId))
            #expect(fromUUID == uuid(account.userId))
            let unlocked = try #require(try PassphraseUnlock.unlock(passphrase: account.rightPassphrase, account: AccountMetadata(userId: upper, metadata: account.metadata)).unlocked)
            #expect(unlocked.keys.bytes == account.masterKey.bytes)
        }
    }

    // MARK: No writes

    @Test func readOnlyUnlockMakesZeroWrites() async throws {
        let cases: [(account: String, passphrase: String?)] = [
            ("migrated", nil),
            ("unmigrated", nil),
            ("unmigrated-v1-key-check", nil),
            ("unmigrated-v1-key-check-version-as-string", nil),
            ("malformed-vault-valid-legacy", nil),
            ("unsupported-vault-valid-legacy", nil),
            ("damaged-wrap-valid-legacy", nil),
            ("migrated", "fake vault passphrase 02"),
            ("unmigrated", "fake vault passphrase 02"),
            ("damaged-wrap-retired-legacy", "fake vault passphrase 01"),
        ]
        for entry in cases {
            let account = vectors.account(entry.account)
            let store = account.store
            // The unlock is handed a reader. It has no write method to call.
            let outcome = try await PassphraseUnlock.unlock(passphrase: entry.passphrase ?? account.rightPassphrase, reader: ReadOnlyView(store: store))
            #expect((outcome.unlocked != nil) == (entry.passphrase == nil), "\(entry.account)")
            #expect(store.writes.isEmpty, "\(entry.account)")
            #expect(store.readCount == 1, "\(entry.account)")
            #expect(store.metadata == account.metadata, "\(entry.account)")
        }

        // The web upgrades a v1 key check from inside its unlock and migrates straight
        // after it. Here both wait for a caller with a store.
        let v1 = vectors.account("unmigrated-v1-key-check")
        #expect(v1.attempts[0].writes.count == 1, "the web's unlock wrote the upgrade")
        let unlocked = try #require(try PassphraseUnlock.unlock(passphrase: v1.rightPassphrase, account: v1.account).unlocked)
        #expect(unlocked.followUp.legacyKeyCheckUpgrade != nil)
        #expect(unlocked.followUp.migration != nil)
    }

    // MARK: Never written over

    @Test func unsupportedOrMalformedVaultIsNeverWrittenOver() async throws {
        let unmigrated = vectors.account("unmigrated")
        let userId = uuid(unmigrated.userId)
        let master = unmigrated.masterKey
        let withRecovery = vectors.account("migrated-with-recovery-wrap")
        let recoveryKeyText = try #require(vectors.procedure("recovery-kit-replace").recoveryKeyText)

        // Tickets and prepared procedures from accounts in good order. Each is then
        // pointed at a server that holds a broken vault.
        let legacy = try #require(try PassphraseUnlock.unlock(passphrase: unmigrated.rightPassphrase, account: unmigrated.account).unlocked)
        let ticket = try #require(legacy.followUp.migration)
        let v1 = vectors.account("unmigrated-v1-key-check")
        let upgrade = try #require(try PassphraseUnlock.unlock(passphrase: v1.rightPassphrase, account: v1.account).unlocked?.followUp.legacyKeyCheckUpgrade)
        let setup = try AccountSetup.prepare(passphrase: "fake setup passphrase 04", userId: userId)

        for (name, broken) in Self.brokenVaults {
            // Migration: the ticket came from an account with no vault. The server now
            // holds one this build cannot read.
            var metadata = unmigrated.metadata
            metadata["vault"] = broken
            let migrationStore = FakeAccountStore(userId: userId, metadata: metadata)
            #expect(try await VaultMigration.migrate(ticket, passphrase: unmigrated.rightPassphrase, store: migrationStore) == .vaultAlreadyPresent, "\(name)")
            #expect(migrationStore.writes.isEmpty, "\(name): migration")

            // An unlock of that account gives no ticket in the first place.
            let unlocked = try #require(try PassphraseUnlock.unlock(passphrase: unmigrated.rightPassphrase, account: AccountMetadata(userId: userId, metadata: metadata)).unlocked)
            #expect(unlocked.followUp.migration == nil, "\(name)")

            // Setup: no salt, so the web would go ahead and write a vault over this one.
            let setupStore = FakeAccountStore(userId: userId, metadata: ["vault": broken])
            await #expect(throws: VaultProcedureError.unreadableStoredValue, "\(name)") {
                try await setup.commit(store: setupStore)
            }
            #expect(setupStore.writes.isEmpty, "\(name): setup")

            // A recovery key cannot be made for it.
            await #expect(throws: VaultProcedureError.notReady, "\(name)") {
                try await RecoveryKit.prepare(keys: master, userId: userId, reader: migrationStore)
            }

            // A recovery kit prepared while the vault was good, committed after it broke.
            let kitStore = vectors.account("migrated").store
            let kit = try await RecoveryKit.prepare(keys: master, userId: userId, reader: kitStore)
            kitStore.metadata["vault"] = broken
            await #expect(throws: VaultProcedureError.notReady, "\(name)") {
                try await kit.commit(store: kitStore)
            }
            #expect(kitStore.writes.isEmpty, "\(name): recovery kit")

            // A recovery-key unlock from cached metadata, then a re-wrap against a
            // server whose vault broke meanwhile.
            var brokenWithRecovery = withRecovery.metadata
            brokenWithRecovery["vault"] = broken
            let resetStore = FakeAccountStore(userId: userId, metadata: brokenWithRecovery)
            let pending = try #require(try await RecoveryUnlock.unlock(recoveryKeyText: recoveryKeyText, cached: withRecovery.account, reader: resetStore).pending)
            await #expect(throws: VaultProcedureError.notReady, "\(name)") {
                try await pending.setPassphrase("Fake new passphrase 05", store: resetStore)
            }
            #expect(resetStore.writes.isEmpty, "\(name): re-wrap")

            // The key-check upgrade writes the three legacy fields and leaves the vault
            // exactly as it was.
            var v1Metadata = v1.metadata
            v1Metadata["vault"] = broken
            let upgradeStore = FakeAccountStore(userId: userId, metadata: v1Metadata)
            #expect(try await LegacyKeyCheckUpgrade.upgrade(upgrade, store: upgradeStore) == .upgraded)
            #expect(upgradeStore.writes.count == 1)
            #expect(upgradeStore.writes.first?["vault"] == nil, "\(name): the upgrade patch must not carry a vault")
            #expect(upgradeStore.metadata["vault"] == broken, "\(name): upgrade")
        }
    }

    @Test func unsupportedOrMalformedRecoveryWrapIsNeverWrittenOver() async throws {
        let migrated = vectors.account("migrated")
        let userId = uuid(migrated.userId)
        let master = migrated.masterKey
        let brokenWraps: [(name: String, wrap: JSONValue)] = [
            ("unsupported", .object(["version": .integer(2), "sealed": .string("AAAA")])),
            ("malformed", .object(["version": .integer(1)])),
            ("not-an-object", .string("wrap")),
        ]

        for (name, wrap) in brokenWraps {
            let metadata = settingVaultField(migrated.metadata, "recoveryWrap", to: wrap)

            // Asked to replace or not, a kit is not made over a wrap this build cannot read.
            for replace in [false, true] {
                let store = FakeAccountStore(userId: userId, metadata: metadata)
                await #expect(throws: VaultProcedureError.unreadableStoredValue, "\(name)") {
                    try await RecoveryKit.prepare(keys: master, userId: userId, replacingExisting: replace, reader: store)
                }
                #expect(store.writes.isEmpty)
            }

            // Prepared while there was no wrap; another device stored this one since.
            let store = migrated.store
            let kit = try await RecoveryKit.prepare(keys: master, userId: userId, reader: store)
            store.metadata = metadata
            await #expect(throws: VaultProcedureError.unreadableStoredValue, "\(name)") {
                try await kit.commit(store: store)
            }
            #expect(store.writes.isEmpty, "\(name)")
            #expect(store.metadata == metadata)

            // The unlock never offers to make a key over it either.
            let unlocked = try #require(try PassphraseUnlock.unlock(passphrase: migrated.rightPassphrase, account: AccountMetadata(userId: userId, metadata: metadata)).unlocked)
            #expect(!unlocked.followUp.offerRecoveryKey, "\(name)")
        }

        // A re-wrap carries a recovery wrap it cannot read over as it is, byte for byte.
        let withRecovery = vectors.account("migrated-with-recovery-wrap")
        let recoveryKeyText = try #require(vectors.procedure("recovery-kit-replace").recoveryKeyText)
        let store = withRecovery.store
        let pending = try #require(try await RecoveryUnlock.unlock(recoveryKeyText: recoveryKeyText, cached: withRecovery.account, reader: store).pending)
        let newer: JSONValue = .object(["version": .integer(2), "sealed": .string("AAAA"), "more": .array([.integer(1), .null])])
        store.metadata = settingVaultField(withRecovery.metadata, "recoveryWrap", to: newer)
        _ = try await pending.setPassphrase("Fake new passphrase 05", store: store)
        #expect(store.writes.count == 1)
        #expect(vaultObject(store.writes[0])["recoveryWrap"] == newer)
        #expect(vaultObject(store.metadata)["recoveryWrap"] == newer)
    }

    // MARK: Wraps

    @Test func recoveryWrapDoesNotOpenAsAPassphraseWrapAndTheReverse() throws {
        let userId = uuid("0a0b0c0d-1111-4222-8333-444455556666")
        let master = try MasterKey(bytes: SwiftVectors.fakeBytes("wrap-kinds:master", 64))
        // One 32-byte key used both ways, and the same version number, so only the AAD
        // prefix tells the two wraps apart.
        let keyBytes = SwiftVectors.fakeBytes("wrap-kinds:key", 32)
        let recoveryKey = try #require(RecoveryKey(bytes: keyBytes))
        let kek = SymmetricKey(data: keyBytes)

        let recoveryWrap = try RecoveryWrap.wrap(master, recoveryKey: recoveryKey, userId: userId, recoveryVersion: 1, now: Date(), random: .labelled("wrap-kinds"))
        let passphraseWrap = try VaultWrap.wrap(master, kek: kek, userId: userId, wrapVersion: 1, iv: SwiftVectors.fakeBytes("wrap-kinds:iv", 12))

        // Each opens as what it is.
        #expect(RecoveryWrap.unwrap(recoveryWrap, recoveryKey: recoveryKey, userId: userId)?.bytes == master.bytes)
        #expect(try VaultWrap.unwrap(wrappedKey: passphraseWrap.wrappedKey, wrapIv: passphraseWrap.wrapIv, wrapVersion: 1, kek: kek, userId: userId).bytes == master.bytes)

        // Neither opens as the other.
        #expect(throws: VaultWrap.Failure.didNotUnwrap) {
            try VaultWrap.unwrap(wrappedKey: recoveryWrap.wrappedKey, wrapIv: recoveryWrap.wrapIv, wrapVersion: 1, kek: kek, userId: userId)
        }
        let asRecovery = RecoveryWrapMetadata(recoveryVersion: 1, wrappedKey: passphraseWrap.wrappedKey, wrapIv: passphraseWrap.wrapIv, createdAt: "")
        #expect(RecoveryWrap.unwrap(asRecovery, recoveryKey: recoveryKey, userId: userId) == nil)

        // And a recovery wrap is bound to its user and its version.
        #expect(RecoveryWrap.unwrap(recoveryWrap, recoveryKey: recoveryKey, userId: uuid("0a0b0c0d-1111-4222-8333-44445555ffff")) == nil)
        let otherVersion = RecoveryWrapMetadata(recoveryVersion: 2, wrappedKey: recoveryWrap.wrappedKey, wrapIv: recoveryWrap.wrapIv, createdAt: recoveryWrap.createdAt)
        #expect(RecoveryWrap.unwrap(otherVersion, recoveryKey: recoveryKey, userId: userId) == nil)
        let otherKey = try #require(RecoveryKey(bytes: SwiftVectors.fakeBytes("wrap-kinds:other-key", 32)))
        #expect(RecoveryWrap.unwrap(recoveryWrap, recoveryKey: otherKey, userId: userId) == nil)
        let changed = RecoveryWrapMetadata(recoveryVersion: 1, wrappedKey: flippingBit(recoveryWrap.wrappedKey, byte: 40), wrapIv: recoveryWrap.wrapIv, createdAt: recoveryWrap.createdAt)
        #expect(RecoveryWrap.unwrap(changed, recoveryKey: recoveryKey, userId: userId) == nil)
    }

    @Test func recoveryKeyThatOpensTheWrapStillHasToPassTheVaultKeyCheck() throws {
        // A recovery wrap from another account's K, placed in this vault under this
        // user's id: it unwraps, and the vault key check then refuses the key.
        let migrated = vectors.account("migrated")
        let userId = uuid(migrated.userId)
        let vault = try #require(VaultMetadata.read(migrated.metadata["vault"]).vault)
        let foreignMaster = try MasterKey(bytes: SwiftVectors.fakeBytes("foreign-master", 64))
        let recoveryKey = try #require(RecoveryKey(bytes: SwiftVectors.fakeBytes("foreign-recovery-key", 32)))
        let foreignWrap = try RecoveryWrap.wrap(foreignMaster, recoveryKey: recoveryKey, userId: userId, recoveryVersion: 1, now: Date(), random: .labelled("foreign"))
        #expect(RecoveryWrap.unwrap(foreignWrap, recoveryKey: recoveryKey, userId: userId) != nil)

        let planted = VaultMetadata(
            wrapVersion: vault.wrapVersion, kekSalt: vault.kekSalt, wrappedKey: vault.wrappedKey, wrapIv: vault.wrapIv,
            keyCheck: vault.keyCheck, keyCheckIv: vault.keyCheckIv, keyCheckVersion: vault.keyCheckVersion,
            migratedAt: vault.migratedAt, recoveryWrap: foreignWrap
        )
        #expect(VaultBuilder.openVault(recoveryKey: recoveryKey, vault: planted, userId: userId) == nil)
    }

    @Test func passphraseThatOpensTheWrapStillHasToPassTheVaultKeyCheck() throws {
        // The wrap opens with the passphrase. The key check beside it was made under
        // another key, so the vault path must not hand out what it unwrapped.
        let migrated = vectors.account("migrated")
        let userId = uuid(migrated.userId)
        let foreignMaster = try MasterKey(bytes: SwiftVectors.fakeBytes("foreign-master", 64))
        let foreignCheck = try KeyCheck.create(key: try foreignMaster.encryptionKey, userId: userId)
        var planted = settingVaultField(migrated.metadata, "keyCheck", to: .string(foreignCheck.keyCheck))
        planted = settingVaultField(planted, "keyCheckIv", to: .string(foreignCheck.keyCheckIv))
        let vault = try #require(VaultMetadata.read(planted["vault"]).vault)
        #expect(try VaultBuilder.unlockVault(passphrase: migrated.rightPassphrase, vault: vault, userId: userId) == nil)

        // The legacy fields still verify, so the account unlocks through them, and the
        // vault is marked as not having opened.
        let viaLegacy = try #require(try PassphraseUnlock.unlock(passphrase: migrated.rightPassphrase, account: AccountMetadata(userId: userId, metadata: planted)).unlocked)
        #expect(viaLegacy.path == .legacyFallback)
        #expect(viaLegacy.keys.bytes == migrated.masterKey.bytes)

        // With the legacy key check retired there is nothing left to verify against.
        var retired = vectors.account("rewrapped").metadata
        let rewrappedUser = uuid(vectors.account("rewrapped").userId)
        let otherCheck = try KeyCheck.create(key: try foreignMaster.encryptionKey, userId: rewrappedUser)
        retired = settingVaultField(retired, "keyCheck", to: .string(otherCheck.keyCheck))
        retired = settingVaultField(retired, "keyCheckIv", to: .string(otherCheck.keyCheckIv))
        #expect(VaultMetadata.read(retired["vault"]).vault != nil)
        let outcome = try PassphraseUnlock.unlock(passphrase: vectors.account("rewrapped").rightPassphrase, account: AccountMetadata(userId: rewrappedUser, metadata: retired))
        #expect(outcome.isWrongPassphrase)
    }

    // MARK: Recovery key text

    @Test func malformedRecoveryKeyIsRefusedBeforeAnythingIsRead() async throws {
        let account = vectors.account("migrated-with-recovery-wrap")
        let right = try #require(vectors.procedure("recovery-kit-replace").recoveryKeyText)
        let bare = right.replacingOccurrences(of: "-", with: "")

        let malformed: [(name: String, text: String)] = [
            ("empty", ""),
            ("one character short", String(bare.dropLast())),
            ("one character long", bare + "A"),
            ("one group short", right.split(separator: "-").dropLast().joined(separator: "-")),
            ("a character outside the alphabet", "9" + bare.dropFirst()),
            ("punctuation", "!" + bare.dropFirst()),
            ("spare bits set", String(bare.dropLast()) + "B"),
            ("spare bits set, read from a digit", String(bare.dropLast()) + "8"),
            ("en dashes", right.replacingOccurrences(of: "-", with: "\u{2013}")),
        ]
        for (name, text) in malformed {
            #expect(RecoveryKey(text: text) == nil, "\(name)")
            let store = account.store
            let outcome = try await RecoveryUnlock.unlock(recoveryKeyText: text, cached: account.account, reader: store)
            #expect(outcome.name == "invalidKey", "\(name)")
            // Refused on its shape alone: no read, no unwrap, no write.
            #expect(store.readCount == 0, "\(name)")
            #expect(store.writes.isEmpty, "\(name)")
        }

        // The format has no checksum. One wrong letter that is still in the alphabet is
        // a well-formed key for some other vault: it is tried, opens nothing and yields
        // no keys.
        let lastOfFirstGroup = right[right.index(right.startIndex, offsetBy: 3)]
        let swapped = lastOfFirstGroup == "A" ? "C" : "A"
        let oneWrong = String(right.prefix(3)) + swapped + String(right.dropFirst(4))
        #expect(RecoveryKey(text: oneWrong) != nil)
        let store = account.store
        let outcome = try await RecoveryUnlock.unlock(recoveryKeyText: oneWrong, cached: account.account, reader: store)
        #expect(outcome.name == "wrongKey")
        #expect(outcome.pending == nil)
        #expect(store.writes.isEmpty)

        // The key that was replaced no longer opens the vault.
        let replaced = try #require(vectors.procedure("recovery-reset").replacedRecoveryKeyText)
        #expect(try await RecoveryUnlock.unlock(recoveryKeyText: replaced, cached: account.account, reader: account.store).name == "wrongKey")

        // The right key, so the refusals above are the key's doing.
        #expect(try await RecoveryUnlock.unlock(recoveryKeyText: right, cached: account.account, reader: account.store).name == "opened")
    }

    @Test func recoveryUnlockIsUnavailableWithoutARecoveryWrapOrASalt() async throws {
        let right = try #require(vectors.procedure("recovery-kit-replace").recoveryKeyText)
        for name in ["migrated", "unmigrated", "migrated-unsupported-recovery-wrap", "migrated-malformed-recovery-wrap", "malformed-vault-valid-legacy", "no-salt"] {
            let account = vectors.account(name)
            let store = account.store
            #expect(try await RecoveryUnlock.unlock(recoveryKeyText: right, cached: account.account, reader: store).name == "unavailable", "\(name)")
            #expect(store.writes.isEmpty)
        }
        // Another account is signed in now.
        let account = vectors.account("migrated-with-recovery-wrap")
        let store = account.store
        store.userId = uuid("0a0b0c0d-1111-4222-8333-44445555ffff")
        await #expect(throws: VaultProcedureError.accountChanged) {
            try await RecoveryUnlock.unlock(recoveryKeyText: right, cached: account.account, reader: store)
        }
    }

    // MARK: The re-wrap

    @Test func rewrapCarriesTheRecoveryWrapAndRetiresTheLegacyKeyCheck() async throws {
        let vector = vectors.procedure("recovery-reset")
        let userId = uuid(vector.userId)
        let oldPassphrase = try #require(vector.oldPassphrase)
        let newPassphrase = "Fake swift passphrase 06"
        let recoveryKeyText = try #require(vector.recoveryKeyText)
        let before = vector.before
        let store = FakeAccountStore(userId: userId, metadata: before)

        let pending = try #require(try await RecoveryUnlock.unlock(recoveryKeyText: recoveryKeyText, cached: AccountMetadata(userId: userId, metadata: before), reader: store).pending)
        let keys = try await pending.setPassphrase(newPassphrase, store: store)
        #expect(keys.bytes == vector.masterKey.bytes)

        // One write, and it carries all of it.
        #expect(store.writes.count == 1)
        let write = try #require(store.writes.first)
        #expect(Set(write.keys) == ["vault", "encryption_key_check", "encryption_key_check_iv", "encryption_key_check_version"])
        let writtenVault = vaultObject(write)
        let oldVault = vaultObject(before)
        #expect(oldVault["recoveryWrap"] != nil)
        #expect(writtenVault["recoveryWrap"] == oldVault["recoveryWrap"], "the recovery wrap must be carried over")
        #expect(writtenVault["futureField"] == oldVault["futureField"], "a field this build does not know must be carried over")
        #expect(oldVault["futureField"] != nil)

        let oldTyped = try #require(VaultMetadata.read(before["vault"]).vault)
        let newTyped = try #require(VaultMetadata.read(store.metadata["vault"]).vault)
        #expect(newTyped.wrapVersion == oldTyped.wrapVersion + 1)
        #expect(newTyped.keyCheckVersion == oldTyped.keyCheckVersion + 1)
        #expect(newTyped.migratedAt == oldTyped.migratedAt)
        #expect(newTyped.kekSalt != oldTyped.kekSalt)
        #expect(newTyped.wrappedKey != oldTyped.wrappedKey)
        #expect(newTyped.recoveryWrap == oldTyped.recoveryWrap)

        // The legacy key check is a new one that K does not open in either format.
        #expect(write["encryption_key_check"] != before["encryption_key_check"])
        #expect(write["encryption_key_check_version"] == .integer(2))
        let retired = StoredKeyCheck(source: .legacy, keyCheck: write["encryption_key_check"]?.stringValue, keyCheckIv: write["encryption_key_check_iv"]?.stringValue, format: .v2)
        #expect(!retired.verifies(keys, userId: userId))
        let retiredAsV1 = StoredKeyCheck(source: .legacy, keyCheck: retired.keyCheck, keyCheckIv: retired.keyCheckIv, format: .v1)
        #expect(!retiredAsV1.verifies(keys, userId: userId))

        // The new passphrase opens the vault; the old one opens nothing.
        let after = AccountMetadata(userId: userId, metadata: store.metadata)
        #expect(try PassphraseUnlock.unlock(passphrase: newPassphrase, account: after).unlocked?.keys.bytes == keys.bytes)
        #expect(try PassphraseUnlock.unlock(passphrase: oldPassphrase, account: after).isWrongPassphrase)

        // The recovery key still opens it.
        #expect(try await RecoveryUnlock.unlock(recoveryKeyText: recoveryKeyText, cached: after, reader: store).name == "opened")

        // Why the retired key check has to travel in the same write: put the old legacy
        // key check back, damage the wrap, and the old passphrase unlocks again through
        // the legacy fallback.
        var damaged = store.metadata
        damaged = settingVaultField(damaged, "wrappedKey", to: .string(flippingBit(newTyped.wrappedKey, byte: 0)))
        #expect(try PassphraseUnlock.unlock(passphrase: oldPassphrase, account: AccountMetadata(userId: userId, metadata: damaged)).isWrongPassphrase)
        var withoutRetirement = damaged
        for field in ["encryption_key_check", "encryption_key_check_iv", "encryption_key_check_version"] {
            withoutRetirement[field] = before[field]
        }
        let reopened = try PassphraseUnlock.unlock(passphrase: oldPassphrase, account: AccountMetadata(userId: userId, metadata: withoutRetirement))
        #expect(reopened.unlocked?.path == .legacyFallback, "without the retired key check the old passphrase would still unlock")
    }

    @Test func writingTheTypedVaultBackLosesWhatTheRawMergeKeeps() async throws {
        // The bug the plan names: decode `vault` into a struct, encode it back, write.
        let vector = vectors.procedure("recovery-reset")
        let userId = uuid(vector.userId)
        var before = vector.before
        // More fields this build does not know, at every level.
        var vault = vaultObject(before)
        vault["anotherFutureField"] = .array([.integer(1), .string("two"), .null, .object(["deep": .bool(true)])])
        if var recoveryWrap = vault["recoveryWrap"]?.objectValue {
            recoveryWrap["futureHint"] = .string("kept")
            vault["recoveryWrap"] = .object(recoveryWrap)
        }
        before["vault"] = .object(vault)
        before["another_future_field"] = .double(1.5)

        // What a struct round trip would write: only the fields the struct declares.
        let typed = try #require(VaultMetadata.read(before["vault"]).vault)
        let roundTripped = typed.jsonFields
        #expect(roundTripped["futureField"] == nil)
        #expect(roundTripped["anotherFutureField"] == nil)
        #expect(roundTripped["recoveryWrap"] == nil)
        #expect(roundTripped.count < vault.count)

        // What the procedures write: the raw object with the new fields laid over it.
        let store = FakeAccountStore(userId: userId, metadata: before)
        let pending = try #require(try await RecoveryUnlock.unlock(recoveryKeyText: vector.recoveryKey, cached: AccountMetadata(userId: userId, metadata: before), reader: store).pending)
        _ = try await pending.setPassphrase("Fake swift passphrase 06", store: store)
        let written = vaultObject(try #require(store.writes.first))
        #expect(written["futureField"] == vault["futureField"])
        #expect(written["anotherFutureField"] == vault["anotherFutureField"])
        #expect(written["recoveryWrap"] == vault["recoveryWrap"], "the recovery wrap keeps its own unknown field too")
        #expect(Set(written.keys) == Set(vault.keys))
        #expect(store.metadata["another_future_field"] == .double(1.5))
        #expect(store.metadata["some_future_field"] == before["some_future_field"])

        // A new recovery key replaces `recoveryWrap` and nothing else.
        let kitStore = FakeAccountStore(userId: userId, metadata: before)
        let kit = try await RecoveryKit.prepare(keys: vector.masterKey, userId: userId, replacingExisting: true, reader: kitStore)
        try await kit.commit(store: kitStore)
        let kitWrite = vaultObject(try #require(kitStore.writes.first))
        #expect(kitWrite["futureField"] == vault["futureField"])
        #expect(kitWrite["anotherFutureField"] == vault["anotherFutureField"])
        #expect(Set(kitWrite.keys) == Set(vault.keys))
        #expect(kitWrite["recoveryWrap"] != vault["recoveryWrap"])
        for field in ["version", "wrapVersion", "kekSalt", "wrappedKey", "wrapIv", "keyCheck", "keyCheckIv", "keyCheckVersion", "migratedAt"] {
            #expect(kitWrite[field] == vault[field], "\(field)")
        }
    }

    @Test func rewrapStopsWhenAnotherDeviceChangedThePassphrase() async throws {
        let vector = vectors.procedure("recovery-reset")
        let userId = uuid(vector.userId)
        let cached = AccountMetadata(userId: userId, metadata: vector.before)
        let recoveryKeyText = try #require(vector.recoveryKeyText)
        // What the other device wrote: the web's own re-wrap of the same account.
        let changedElsewhere = vector.after

        // Changed before this device started.
        do {
            let store = FakeAccountStore(userId: userId, metadata: vector.before)
            let pending = try #require(try await RecoveryUnlock.unlock(recoveryKeyText: recoveryKeyText, cached: cached, reader: store).pending)
            store.metadata = changedElsewhere
            await #expect(throws: VaultProcedureError.changedElsewhere) {
                try await pending.setPassphrase("Fake swift passphrase 06", store: store)
            }
            #expect(store.writes.isEmpty)
        }

        // Changed while Argon2id ran: the first read still shows the old wrap, the read
        // just before the write shows the new one.
        do {
            let store = FakeAccountStore(userId: userId, metadata: vector.before)
            let pending = try #require(try await RecoveryUnlock.unlock(recoveryKeyText: recoveryKeyText, cached: cached, reader: store).pending)
            let readsSoFar = store.readCount
            store.beforeRead { number, metadata, _ in
                if number == readsSoFar + 2 { metadata = changedElsewhere }
            }
            await #expect(throws: VaultProcedureError.changedElsewhere) {
                try await pending.setPassphrase("Fake swift passphrase 06", store: store)
            }
            #expect(store.writes.isEmpty)
            #expect(store.metadata == changedElsewhere)
        }

        // Another account signed in.
        do {
            let store = FakeAccountStore(userId: userId, metadata: vector.before)
            let pending = try #require(try await RecoveryUnlock.unlock(recoveryKeyText: recoveryKeyText, cached: cached, reader: store).pending)
            store.userId = uuid("0a0b0c0d-1111-4222-8333-44445555ffff")
            await #expect(throws: VaultProcedureError.accountChanged) {
                try await pending.setPassphrase("Fake swift passphrase 06", store: store)
            }
            #expect(store.writes.isEmpty)
        }
    }

    @Test func lostResponseThenARetryDoesNotWrapTwice() async throws {
        let vector = vectors.procedure("recovery-reset")
        let userId = uuid(vector.userId)
        let store = FakeAccountStore(userId: userId, metadata: vector.before)
        let pending = try #require(try await RecoveryUnlock.unlock(recoveryKeyText: vector.recoveryKey, cached: AccountMetadata(userId: userId, metadata: vector.before), reader: store).pending)
        let baseVersion = try #require(VaultMetadata.read(vector.before["vault"]).vault?.wrapVersion)

        // The write lands; the answer is lost.
        store.script(writes: .applyThenFail)
        await #expect(throws: FakeStoreError.self) {
            try await pending.setPassphrase("Fake swift passphrase 06", store: store)
        }
        #expect(store.writes.count == 1)
        #expect(VaultMetadata.read(store.metadata["vault"]).vault?.wrapVersion == baseVersion + 1)

        // The retry sees its own wrap on the server, finds the passphrase opens it, and
        // is done without a second write.
        let keys = try await pending.setPassphrase("Fake swift passphrase 06", store: store)
        #expect(keys.bytes == vector.masterKey.bytes)
        #expect(store.writes.count == 1)
        #expect(VaultMetadata.read(store.metadata["vault"]).vault?.wrapVersion == baseVersion + 1)

        // A retry with a different passphrase is a new change, on top of the first.
        let again = try await pending.setPassphrase("Fake swift passphrase 07", store: store)
        #expect(again.bytes == keys.bytes)
        #expect(store.writes.count == 2)
        #expect(VaultMetadata.read(store.metadata["vault"]).vault?.wrapVersion == baseVersion + 2)
        let after = AccountMetadata(userId: userId, metadata: store.metadata)
        #expect(try PassphraseUnlock.unlock(passphrase: "Fake swift passphrase 07", account: after).unlocked != nil)
        #expect(try PassphraseUnlock.unlock(passphrase: "Fake swift passphrase 06", account: after).isWrongPassphrase)
    }

    // MARK: Keys held back

    @Test func recoveryUnlockReleasesNoKeysUntilTheRewrapIsStored() async throws {
        let vector = vectors.procedure("recovery-reset")
        let userId = uuid(vector.userId)
        let cached = AccountMetadata(userId: userId, metadata: vector.before)
        let store = FakeAccountStore(userId: userId, metadata: vector.before)
        let outcome = try await RecoveryUnlock.unlock(recoveryKeyText: vector.recoveryKey, cached: cached, reader: store)
        let pending = try #require(outcome.pending)
        // The unlock itself wrote nothing.
        #expect(store.writes.isEmpty)

        // A passphrase the policy refuses: no read, no write, no keys.
        let readsBefore = store.readCount
        for (weak, violation) in [("fake pass 1", PassphrasePolicy.Violation.tooShort), ("abcdefghijkl", .tooFewCharacterClasses), ("", .tooShort)] {
            await #expect(throws: violation, "\(weak)") {
                try await pending.setPassphrase(weak, store: store)
            }
        }
        #expect(store.readCount == readsBefore)
        #expect(store.writes.isEmpty)

        // The server refuses the write: no keys.
        store.script(writes: .fail)
        await #expect(throws: FakeStoreError.self) {
            try await pending.setPassphrase("Fake swift passphrase 06", store: store)
        }
        #expect(store.metadata == vector.before)

        // The write is accepted but does not read back: no keys.
        let readsNow = store.readCount
        let before = vector.before
        store.beforeRead { number, metadata, _ in
            if number == readsNow + 3 { metadata = before }
        }
        await #expect(throws: VaultProcedureError.notPersisted) {
            try await pending.setPassphrase("Fake swift passphrase 06", store: store)
        }
        store.beforeRead { _, _, _ in }

        // Closed: no keys, ever.
        let closedStore = FakeAccountStore(userId: userId, metadata: vector.before)
        let closed = try #require(try await RecoveryUnlock.unlock(recoveryKeyText: vector.recoveryKey, cached: cached, reader: closedStore).pending)
        await closed.discard()
        await #expect(throws: VaultProcedureError.discarded) {
            try await closed.setPassphrase("Fake swift passphrase 06", store: closedStore)
        }
        #expect(closedStore.writes.isEmpty)

        // Only a stored, read-back re-wrap hands the keys over.
        let keys = try await pending.setPassphrase("Fake swift passphrase 06", store: store)
        #expect(keys.bytes == vector.masterKey.bytes)
    }

    // MARK: Passphrase policy

    @Test func weakNewPassphraseIsRefusedByEveryProcedureThatTakesOne() async throws {
        let userId = uuid("0a0b0c0d-1111-4222-8333-444455556666")
        // 11 UTF-16 code units; 12 with one character class; 6 emoji, which is 12 code
        // units and one class.
        let refused: [(String, PassphrasePolicy.Violation)] = [
            ("fake pass 1", .tooShort),
            ("abcdefghijkl", .tooFewCharacterClasses),
            ("123456789012", .tooFewCharacterClasses),
            (String(repeating: "\u{1F600}", count: 6), .tooFewCharacterClasses),
            // 5 letters and 3 emoji: 11 code units. Swift's `count` says 8.
            ("aaaaa" + String(repeating: "\u{1F600}", count: 3), .tooShort),
            // 6 composed letters: 6 code units.
            (String(repeating: "\u{E9}", count: 6), .tooShort),
        ]
        for (passphrase, violation) in refused {
            #expect(PassphrasePolicy.validate(passphrase) == violation, "\(passphrase)")
            #expect(throws: violation, "\(passphrase)") {
                try AccountSetup.prepare(passphrase: passphrase, userId: userId)
            }
        }

        // Counted the web's way these pass, though Swift's `count` is under 12.
        for passphrase in ["aaaaaa" + String(repeating: "\u{1F600}", count: 3), String(repeating: "e\u{301}", count: 6)] {
            #expect(passphrase.count < 12)
            #expect(passphrase.utf16.count == 12)
            #expect(PassphrasePolicy.validate(passphrase) == nil, "\(passphrase)")
        }
    }
}
