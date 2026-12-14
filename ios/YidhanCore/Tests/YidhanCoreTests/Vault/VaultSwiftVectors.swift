import CryptoKit
import Foundation
import Testing
@testable import YidhanCore

/// The vault part of `swift-vectors.json`: accounts the Swift procedures built, for the
/// web to unlock. Each account is made by running the real procedure against the fake
/// store, with fixed fake bytes and a fixed clock, so the file does not change between
/// runs.
///
/// The recovery key text, passphrase policy and metadata classes use the web vector
/// file's inputs and record what Swift answers. The web test then answers the same
/// inputs itself.
extension SwiftVectors {
    static let vaultPassphrase = "fake swift vault passphrase 01"
    static let vaultNewPassphrase = "Fake swift vault passphrase 02"
    static let setupPassphrase = "fake swift setup passphrase 03"

    static func vault() async throws -> [String: Any] {
        var accounts: [[String: Any]] = []

        // An account that has never migrated, as the web's first setup left it.
        let legacySalt = fakeBytes("vault:legacy-salt", 16)
        let legacyMaster = try KeyDerivation.legacyMasterKey(passphrase: vaultPassphrase, salt: legacySalt)
        let legacyCheck = try KeyCheck.create(key: try legacyMaster.encryptionKey, userId: userId, iv: fakeBytes("vault:legacy-key-check-iv", 12))
        let unmigrated: [String: JSONValue] = [
            "encryption_salt": .string(Base64.encode(legacySalt)),
            "encryption_key_check": .string(legacyCheck.keyCheck),
            "encryption_key_check_iv": .string(legacyCheck.keyCheckIv),
            "encryption_key_check_version": .integer(legacyCheck.format.rawValue),
            "encryption_version": .integer(1),
            "some_future_field": .object(["kept": .bool(true)]),
        ]

        // Migrated by Swift.
        let store = FakeAccountStore(userId: userId, metadata: unmigrated)
        let first = try unlocked(vaultPassphrase, store)
        let ticket = try #require(first.followUp.migration)
        let migrated = try await VaultMigration.migrate(
            ticket, passphrase: vaultPassphrase, store: store,
            now: isoDate("2026-12-13T08:09:10.011Z"), random: .labelled("vault:migration")
        )
        #expect(migrated == .migrated)
        accounts.append(try account("migrated", store: store, passphrase: vaultPassphrase, master: legacyMaster))

        // A first recovery key.
        let firstKit = try await RecoveryKit.prepare(
            keys: legacyMaster, userId: userId, replacingExisting: false, reader: store,
            now: isoDate("2026-12-13T08:10:00.000Z"), random: .labelled("vault:recovery-kit-first")
        )
        try await firstKit.commit(store: store)
        accounts.append(try account("with-recovery-key", store: store, passphrase: vaultPassphrase, master: legacyMaster, recoveryKeyText: firstKit.recoveryKeyText))

        // Replaced by a second one.
        let secondKit = try await RecoveryKit.prepare(
            keys: legacyMaster, userId: userId, replacingExisting: true, reader: store,
            now: isoDate("2026-12-13T08:11:00.500Z"), random: .labelled("vault:recovery-kit-second")
        )
        try await secondKit.commit(store: store)
        accounts.append(try account(
            "recovery-key-replaced", store: store, passphrase: vaultPassphrase, master: legacyMaster,
            recoveryKeyText: secondKit.recoveryKeyText, replacedRecoveryKeyText: firstKit.recoveryKeyText
        ))

        // The passphrase is forgotten: the recovery key opens the vault and a new
        // passphrase is set.
        let opened = try await RecoveryUnlock.unlock(
            recoveryKeyText: secondKit.recoveryKeyText,
            cached: AccountMetadata(userId: userId, metadata: store.metadata),
            reader: store,
            random: .labelled("vault:rewrap")
        )
        let pending = try #require(opened.pending)
        let rewrappedKeys = try await pending.setPassphrase(vaultNewPassphrase, store: store)
        #expect(rewrappedKeys.bytes == legacyMaster.bytes)
        accounts.append(try account(
            "rewrapped", store: store, passphrase: vaultNewPassphrase, master: legacyMaster,
            recoveryKeyText: secondKit.recoveryKeyText, replacedRecoveryKeyText: firstKit.recoveryKeyText,
            oldPassphrase: vaultPassphrase
        ))

        // A v1 legacy key check, upgraded by Swift. The web writes its own upgrade when
        // it meets a v1 check, so a web unlock that writes nothing has read this one as v2.
        let v1Salt = fakeBytes("vault:v1-salt", 16)
        let v1Master = try KeyDerivation.legacyMasterKey(passphrase: vaultPassphrase, salt: v1Salt)
        let v1Iv = fakeBytes("vault:v1-key-check-iv", 12)
        let v1Sealed = try AESGCM.seal(Data("yidhan-key-check-v1".utf8), key: try v1Master.encryptionKey, iv: v1Iv, aad: Data())
        let v1Store = FakeAccountStore(userId: userId, metadata: [
            "encryption_salt": .string(Base64.encode(v1Salt)),
            "encryption_key_check": .string(Base64.encode(v1Sealed)),
            "encryption_key_check_iv": .string(Base64.encode(v1Iv)),
        ])
        let v1Unlocked = try unlocked(vaultPassphrase, v1Store)
        let upgrade = try #require(v1Unlocked.followUp.legacyKeyCheckUpgrade)
        #expect(try await LegacyKeyCheckUpgrade.upgrade(upgrade, store: v1Store, random: .labelled("vault:key-check-upgrade")) == .upgraded)
        accounts.append(try account("legacy-key-check-upgraded", store: v1Store, passphrase: vaultPassphrase, master: v1Master))

        // A new account, set up on the iPhone.
        let newStore = FakeAccountStore(userId: otherUserId, metadata: [:])
        let setup = try AccountSetup.prepare(
            passphrase: setupPassphrase, userId: otherUserId,
            now: isoDate("2026-12-13T09:00:00.007Z"), random: .labelled("vault:setup")
        )
        let setupRecoveryKey = await setup.recoveryKeyText
        let newMaster = try await setup.commit(store: newStore)
        accounts.append(try account("new-account", store: newStore, passphrase: setupPassphrase, master: newMaster, recoveryKeyText: setupRecoveryKey))

        // Recovery key text: the web's inputs, Swift's answers.
        let text = Fixtures.web.recoveryKeyText
        let format: [[String: Any]] = try text.format.map { vector in
            let key = try #require(RecoveryKey(bytes: unhex(vector.bytesHex)))
            return ["name": vector.name, "bytesHex": vector.bytesHex, "text": key.text]
        }
        let parse: [[String: Any]] = text.parse.map { vector in
            let key = RecoveryKey(text: vector.input)
            return ["name": vector.name, "input": vector.input, "bytesHex": key.map { $0.bytes.hex as Any } ?? NSNull()]
        }

        // Passphrase policy: the web's inputs, Swift's answers.
        let policy: [[String: Any]] = Fixtures.web.passphrasePolicy.cases.map { vector in
            let strength = PassphrasePolicy.strength(of: vector.passphrase)
            return [
                "name": vector.name,
                "passphrase": vector.passphrase,
                "utf16Length": vector.passphrase.utf16.count,
                "strength": strength.map { ["label": $0.label.rawValue, "score": $0.score] as Any } ?? NSNull(),
                "error": PassphrasePolicy.validate(vector.passphrase).map { $0.message as Any } ?? NSNull(),
            ]
        }

        // Metadata classes: the web's stored values, Swift's reading of each.
        let classes = Fixtures.web.vault.metadataClasses
        let vaultClasses: [[String: Any]] = try classes.vault.map { vector in
            let read = VaultMetadata.read(vector.stored)
            var entry: [String: Any] = ["name": vector.name, "present": vector.present, "status": read.statusName]
            if let stored = vector.stored { entry["raw"] = try foundationObject(stored) }
            if let vault = read.vault {
                entry["wrapVersion"] = vault.wrapVersion
                entry["keyCheckVersion"] = vault.keyCheckVersion
                entry["hasRecoveryWrap"] = vault.recoveryWrap != nil
            }
            return entry
        }
        let recoveryClasses: [[String: Any]] = try classes.recoveryWrap.map { vector in
            let read = RecoveryWrapMetadata.read(vector.stored)
            var entry: [String: Any] = ["name": vector.name, "present": vector.present, "status": read.statusName]
            if let stored = vector.stored { entry["raw"] = try foundationObject(stored) }
            return entry
        }

        return [
            "accounts": accounts,
            "recoveryKeyText": ["format": format, "parse": parse],
            "passphrasePolicy": ["minimumLength": PassphrasePolicy.minimumUTF16Count, "cases": policy],
            "metadataClasses": ["vault": vaultClasses, "recoveryWrap": recoveryClasses],
        ]
    }

    /// One account as the store now holds it, with what Swift's own unlock makes of it.
    /// The web test must reach the same answers.
    private static func account(
        _ name: String,
        store: FakeAccountStore,
        passphrase: String,
        master: MasterKey,
        recoveryKeyText: String? = nil,
        replacedRecoveryKeyText: String? = nil,
        oldPassphrase: String? = nil
    ) throws -> [String: Any] {
        let metadata = store.metadata
        let result = try unlocked(passphrase, store)
        #expect(result.keys.bytes == master.bytes, "\(name)")
        let vault = VaultMetadata.read(metadata["vault"])
        let recovery = RecoveryWrapMetadata.read(metadata["vault"]?.objectValue?["recoveryWrap"])

        var expect: [String: Any] = [
            "vaultStatus": vault.statusName,
            "recoveryWrapStatus": recovery.statusName,
            "path": String(describing: result.path),
            "hasMigration": result.followUp.migration != nil,
            "hasLegacyKeyCheckUpgrade": result.followUp.legacyKeyCheckUpgrade != nil,
            "offerRecoveryKey": result.followUp.offerRecoveryKey,
            "keyCheckSource": StoredKeyCheck.select(from: metadata).source == .vault ? "vault" : "legacy",
        ]
        if let valid = vault.vault {
            expect["wrapVersion"] = valid.wrapVersion
            expect["keyCheckVersion"] = valid.keyCheckVersion
            expect["migratedAt"] = valid.migratedAt
            if let wrap = valid.recoveryWrap {
                expect["recoveryVersion"] = wrap.recoveryVersion
            }
        }

        var entry: [String: Any] = [
            "name": name,
            "userId": store.userId.value,
            "passphrase": passphrase,
            "passphraseUtf8Hex": Data(passphrase.utf8).hex,
            "masterKeyHex": master.bytes.hex,
            "metadata": try foundationObject(.object(metadata)),
            "expect": expect,
        ]
        if let recoveryKeyText { entry["recoveryKeyText"] = recoveryKeyText }
        if let replacedRecoveryKeyText { entry["replacedRecoveryKeyText"] = replacedRecoveryKeyText }
        if let oldPassphrase { entry["oldPassphrase"] = oldPassphrase }
        return entry
    }

    private static func unlocked(_ passphrase: String, _ store: FakeAccountStore) throws -> PassphraseUnlock.Unlocked {
        let account = AccountMetadata(userId: store.userId, metadata: store.metadata)
        return try #require(try PassphraseUnlock.unlock(passphrase: passphrase, account: account).unlocked)
    }

    /// A `JSONValue` as `JSONSerialization` wants it.
    static func foundationObject(_ value: JSONValue) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value), options: [.fragmentsAllowed])
    }
}

/// The Swift-built accounts, opened again in Swift from the committed file. The web
/// test does the same with the web code.
@Suite("Swift vectors: vault")
struct VaultSwiftVectorTests {
    @Test func committedAccountsOpenInSwift() async throws {
        let file = try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: Fixtures.swiftVectorsURL))
        guard case .array(let accounts)? = file["vault"]?.objectValue?["accounts"] else {
            Issue.record("swift-vectors.json has no vault accounts")
            return
        }
        #expect(accounts.count == 6)
        for entry in accounts {
            let object = try #require(entry.objectValue)
            let name = try #require(object["name"]?.stringValue)
            let userId = uuid(try #require(object["userId"]?.stringValue))
            let metadata = try #require(object["metadata"]?.objectValue)
            let master = try MasterKey(bytes: unhex(try #require(object["masterKeyHex"]?.stringValue)))
            let account = AccountMetadata(userId: userId, metadata: metadata)
            let store = FakeAccountStore(userId: userId, metadata: metadata)

            let passphrase = try #require(object["passphrase"]?.stringValue)
            #expect(try PassphraseUnlock.unlock(passphrase: passphrase, account: account).unlocked?.keys.bytes == master.bytes, "\(name)")
            #expect(try PassphraseUnlock.unlock(passphrase: passphrase + " ", account: account).isWrongPassphrase, "\(name)")
            if let old = object["oldPassphrase"]?.stringValue {
                #expect(try PassphraseUnlock.unlock(passphrase: old, account: account).isWrongPassphrase, "\(name)")
            }
            if let text = object["recoveryKeyText"]?.stringValue {
                #expect(try await RecoveryUnlock.unlock(recoveryKeyText: text, cached: account, reader: store).name == "opened", "\(name)")
            }
            if let replaced = object["replacedRecoveryKeyText"]?.stringValue {
                #expect(try await RecoveryUnlock.unlock(recoveryKeyText: replaced, cached: account, reader: store).name == "wrongKey", "\(name)")
            }
            #expect(store.writes.isEmpty, "\(name)")
        }
    }

    @Test func rewrapMovedTheVersionsAndKeptTheRecoveryWrap() async throws {
        let vault = try await SwiftVectors.vault()
        let accounts = try #require(vault["accounts"] as? [[String: Any]])
        func expectation(_ name: String) throws -> [String: Any] {
            let account = try #require(accounts.first { $0["name"] as? String == name })
            return try #require(account["expect"] as? [String: Any])
        }
        let before = try expectation("recovery-key-replaced")
        let after = try expectation("rewrapped")
        #expect(before["wrapVersion"] as? Int == 1)
        #expect(after["wrapVersion"] as? Int == 2)
        #expect(before["keyCheckVersion"] as? Int == 1)
        #expect(after["keyCheckVersion"] as? Int == 2)
        #expect(before["recoveryVersion"] as? Int == 2)
        #expect(after["recoveryVersion"] as? Int == 2)
        #expect(after["migratedAt"] as? String == before["migratedAt"] as? String)
        #expect(after["offerRecoveryKey"] as? Bool == false)
        #expect(after["path"] as? String == "vault")
        #expect(try expectation("legacy-key-check-upgraded")["hasLegacyKeyCheckUpgrade"] as? Bool == false)
        #expect(try expectation("legacy-key-check-upgraded")["hasMigration"] as? Bool == true)
        #expect(try expectation("new-account")["offerRecoveryKey"] as? Bool == false)
        #expect(try expectation("migrated")["offerRecoveryKey"] as? Bool == true)
    }
}
