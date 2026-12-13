import CryptoKit
import Foundation
import Testing
@testable import YidhanCore

/// The vault parts of `web-vectors.json`, checked against the Swift port.
///
/// The procedure vectors are the web's own service functions run against a fake
/// account. Each records the random bytes it drew and the exact metadata it wrote. The
/// Swift procedure is given the same bytes and must write the same patch.
@Suite("Web vectors: vault")
struct VaultWebVectorTests {
    let web = Fixtures.web
    var vectors: VaultVectors { web.vault }

    @Test func vectorFileHasEveryVaultPart() {
        // A floor, so a file that lost its vectors fails instead of passing on nothing.
        #expect(vectors.accounts.count >= 25)
        #expect(vectors.accounts.reduce(0) { $0 + $1.attempts.count } >= 35)
        #expect(Set(vectors.procedures.map(\.name)) == ["migration", "legacy-key-check-upgrade", "recovery-kit-first", "recovery-kit-replace", "recovery-reset", "setup"])
        #expect(vectors.metadataClasses.vault.count >= 80)
        #expect(vectors.metadataClasses.recoveryWrap.count >= 30)
        #expect(web.recoveryKeyText.format.count >= 7)
        #expect(web.recoveryKeyText.parse.count >= 45)
        #expect(web.passphrasePolicy.cases.count >= 70)
    }

    // MARK: Reading the metadata

    @Test func vaultMetadataClassifiesAsTheWebDoes() {
        for vector in vectors.metadataClasses.vault {
            let read = VaultMetadata.read(vector.stored)
            #expect(read.statusName == vector.status, "\(vector.name)")
            #expect(read.vault?.wrapVersion == vector.wrapVersion, "\(vector.name)")
            #expect(read.vault?.keyCheckVersion == vector.keyCheckVersion, "\(vector.name)")
            #expect(read.vault.map { $0.recoveryWrap != nil } == vector.hasRecoveryWrap, "\(vector.name)")
            if let object = vector.stored?.objectValue {
                #expect(RecoveryWrapMetadata.read(object["recoveryWrap"]).statusName == vector.recoveryWrapStatus, "\(vector.name)")
            } else {
                #expect(vector.recoveryWrapStatus == nil)
            }
        }
        let statuses = Set(vectors.metadataClasses.vault.map(\.status))
        #expect(statuses == ["absent", "valid", "unsupported", "malformed"])
    }

    @Test func recoveryWrapClassifiesAsTheWebDoes() {
        for vector in vectors.metadataClasses.recoveryWrap {
            let read = RecoveryWrapMetadata.read(vector.stored)
            #expect(read.statusName == vector.status, "\(vector.name)")
            if case .valid(let wrap) = read {
                #expect(wrap.recoveryVersion == vector.recoveryVersion, "\(vector.name)")
            } else {
                #expect(vector.recoveryVersion == nil, "\(vector.name)")
            }
        }
    }

    @Test func numbersReadAsJavaScriptReadsThem() {
        // JSON `1.0` is the number 1 to JavaScript. The vector file cannot hold `1.0`
        // (JSON.stringify writes `1`), so this is checked by hand.
        let valid = vectors.account("migrated").metadata
        for (field, value): (String, JSONValue) in [("version", .double(1)), ("wrapVersion", .double(1)), ("keyCheckVersion", .double(3))] {
            #expect(VaultMetadata.read(settingVaultField(valid, field, to: value)["vault"]).statusName == "valid", "\(field)")
        }
        #expect(VaultMetadata.read(settingVaultField(valid, "version", to: .double(1.5))["vault"]).statusName == "unsupported")
        #expect(VaultMetadata.read(settingVaultField(valid, "version", to: .bool(true))["vault"]).statusName == "unsupported")
        #expect(VaultMetadata.read(settingVaultField(valid, "wrapVersion", to: .bool(true))["vault"]).statusName == "malformed")
        // Above 2^53 - 1 a JavaScript number no longer prints as its digits, and the
        // version goes into an AAD as text. Refused here.
        #expect(VaultMetadata.read(settingVaultField(valid, "wrapVersion", to: .integer(9_007_199_254_740_992))["vault"]).statusName == "malformed")
        #expect(VaultMetadata.read(settingVaultField(valid, "wrapVersion", to: .double(1e300))["vault"]).statusName == "malformed")
        #expect(VaultMetadata.read(settingVaultField(valid, "wrapVersion", to: .integer(9_007_199_254_740_991))["vault"]).statusName == "valid")
    }

    @Test func legacyKeyCheckVersionParsesFromUntypedJSON() throws {
        // The same vectors as 165-1's parser over `Any`, through `JSONValue`.
        let data = try Data(contentsOf: Fixtures.webVectorsURL)
        let file = try JSONDecoder().decode([String: JSONValue].self, from: data)
        let entries = try #require(file["keyChecks"]?.objectValue?["legacyVersions"])
        guard case .array(let versions) = entries else {
            Issue.record("legacyVersions is not an array")
            return
        }
        #expect(versions.count == web.keyChecks.legacyVersions.count)
        for (entry, typed) in zip(versions, web.keyChecks.legacyVersions) {
            let object = try #require(entry.objectValue)
            let stored = typed.present ? (object["stored"] ?? .null) : nil
            #expect(KeyCheckFormat.ofLegacyKeyCheck(stored: stored)?.rawValue == typed.format, "\(typed.name)")
        }
        #expect(KeyCheckFormat.ofLegacyKeyCheck(stored: .double(1)) == .v1)
        #expect(KeyCheckFormat.ofLegacyKeyCheck(stored: .double(2)) == .v2)
    }

    // MARK: Recovery key text

    @Test func recoveryKeyTextFormatsAsTheWebDoes() throws {
        #expect(web.recoveryKeyText.byteCount == RecoveryKey.byteCount)
        for vector in web.recoveryKeyText.format {
            let key = try #require(RecoveryKey(bytes: unhex(vector.bytesHex)))
            #expect(sameBytes(key.text, vector.text), "\(vector.name)")
            #expect(RecoveryKey(text: vector.text)?.bytes.hex == vector.bytesHex, "\(vector.name)")
            // 52 characters in 13 groups of four.
            #expect(key.text.utf8.count == 64)
            #expect(key.text.split(separator: "-").map(\.count) == Array(repeating: 4, count: 13))
        }
    }

    @Test func recoveryKeyTextParsesAsTheWebDoes() {
        for vector in web.recoveryKeyText.parse {
            #expect(RecoveryKey(text: vector.input)?.bytes.hex == vector.bytesHex, "\(vector.name)")
        }
        let canonical = RecoveryKey(text: web.recoveryKeyText.canonical)
        #expect(canonical != nil)
        #expect(canonical?.text == web.recoveryKeyText.canonical)
        #expect(web.recoveryKeyText.parse.filter { $0.bytesHex == nil }.count >= 20)
        #expect(web.recoveryKeyText.parse.filter { $0.bytesHex == canonical?.bytes.hex }.count >= 20)
    }

    // MARK: Passphrase policy

    @Test func passphrasePolicyMatchesTheWeb() {
        #expect(web.passphrasePolicy.minimumLength == PassphrasePolicy.minimumUTF16Count)
        for vector in web.passphrasePolicy.cases {
            #expect(vector.passphrase.utf16.count == vector.utf16Length, "\(vector.name): the file changed the passphrase")
            let strength = PassphrasePolicy.strength(of: vector.passphrase)
            #expect(strength?.label.rawValue == vector.strength?.label, "\(vector.name)")
            #expect(strength?.score == vector.strength?.score, "\(vector.name)")
            // The web's message, word for word.
            #expect(PassphrasePolicy.validate(vector.passphrase)?.message == vector.error, "\(vector.name)")
        }
        let refusals = Set(web.passphrasePolicy.cases.compactMap(\.error))
        #expect(refusals.count == 2, "too short, and too few character classes")
        #expect(web.passphrasePolicy.cases.contains { $0.error == nil })
    }

    // MARK: Unlock

    /// How Swift reached the keys, by account. The web does not report this.
    static let expectedPaths: [String: PassphraseUnlock.Path] = [
        "unmigrated": .legacy,
        "unmigrated-v1-key-check": .legacy,
        "unmigrated-v1-key-check-version-as-string": .legacy,
        "unmigrated-key-check-version-as-string": .legacy,
        "migrated": .vault,
        "migrated-with-recovery-wrap": .vault,
        "migrated-unsupported-recovery-wrap": .vault,
        "migrated-malformed-recovery-wrap": .vault,
        "migrated-unknown-key-check-version": .vault,
        "malformed-vault-valid-legacy": .legacy,
        "unsupported-vault-valid-legacy": .legacy,
        "non-object-vault-valid-legacy": .legacy,
        "damaged-wrap-valid-legacy": .legacyFallback,
        "rewrapped": .vault,
        "new-account": .vault,
    ]

    @Test func everyUnlockAttemptMatchesTheWebAndWritesNothing() async throws {
        for account in vectors.accounts {
            for attempt in account.attempts {
                let label = "\(account.name) with \(attempt.passphrase)"
                #expect(Data(attempt.passphrase.utf8).hex == attempt.passphraseUtf8Hex)
                let store = account.store

                let outcome: PassphraseUnlock.Outcome
                do {
                    outcome = try await PassphraseUnlock.unlock(passphrase: attempt.passphrase, reader: ReadOnlyView(store: store))
                } catch let failure as PassphraseUnlock.Failure {
                    switch failure {
                    case .notSetUp:
                        #expect(attempt.result == "not-set-up", "\(label)")
                    case .incompleteKeyCheck:
                        #expect(attempt.result == "error" && attempt.error?.contains("incomplete") == true, "\(label)")
                    case .unsupportedKeyCheckFormat:
                        #expect(attempt.result == "error" && attempt.error?.contains("unsupported format") == true, "\(label)")
                    case .invalidSalt:
                        Issue.record("\(label): invalid salt")
                    }
                    #expect(store.writes.isEmpty, "\(label)")
                    continue
                }

                switch outcome {
                case .wrongPassphrase:
                    #expect(attempt.result == "wrong", "\(label)")
                case .unlocked(let unlocked):
                    #expect(attempt.result == "unlocked", "\(label)")
                    #expect(unlocked.keys.bytes.hex == attempt.masterKeyHex, "\(label)")
                    #expect((unlocked.followUp.migration != nil) == attempt.hasMigration, "\(label)")
                    #expect(unlocked.followUp.offerRecoveryKey == attempt.offerRecoveryKey, "\(label)")
                    #expect(unlocked.path == Self.expectedPaths[account.name], "\(label)")
                    // The web's unlock wrote exactly when Swift returns an upgrade ticket.
                    #expect((unlocked.followUp.legacyKeyCheckUpgrade != nil) == !attempt.writes.isEmpty, "\(label)")
                }
                // Whatever the web's unlock wrote, this one wrote nothing.
                #expect(store.writes.isEmpty, "\(label)")
                #expect(store.readCount == 1, "\(label)")
                #expect(store.metadata == account.metadata, "\(label)")
            }
        }
    }

    // MARK: Procedures, byte for byte

    @Test func migrationWritesTheWebsPatch() async throws {
        let vector = vectors.procedure("migration")
        let userId = uuid(vector.userId)
        let passphrase = try #require(vector.passphrase)
        let store = FakeAccountStore(userId: userId, metadata: vector.before)
        let random = FixedRandomQueue(hex: vector.randomHex)

        let unlocked = try #require(try PassphraseUnlock.unlock(passphrase: passphrase, account: AccountMetadata(userId: userId, metadata: vector.before)).unlocked)
        let ticket = try #require(unlocked.followUp.migration)
        let outcome = try await VaultMigration.migrate(ticket, passphrase: passphrase, store: store, now: isoDate(try #require(vector.now)), random: random.random)

        #expect(outcome == .migrated)
        #expect(store.writes == vector.writes)
        #expect(store.metadata == vector.after)
        #expect(random.remaining == 0)
        // One key in the patch: the legacy fields are not touched.
        #expect(store.writes.first.map { Set($0.keys) } == ["vault"])
        #expect(try PassphraseUnlock.unlock(passphrase: passphrase, account: AccountMetadata(userId: userId, metadata: store.metadata)).unlocked?.path == .vault)
    }

    @Test func legacyKeyCheckUpgradeWritesTheWebsPatch() async throws {
        let vector = vectors.procedure("legacy-key-check-upgrade")
        let userId = uuid(vector.userId)
        let passphrase = try #require(vector.passphrase)
        let store = FakeAccountStore(userId: userId, metadata: vector.before)
        let random = FixedRandomQueue(hex: vector.randomHex)

        let unlocked = try #require(try PassphraseUnlock.unlock(passphrase: passphrase, account: AccountMetadata(userId: userId, metadata: vector.before)).unlocked)
        let ticket = try #require(unlocked.followUp.legacyKeyCheckUpgrade)
        #expect(try await LegacyKeyCheckUpgrade.upgrade(ticket, store: store, random: random.random) == .upgraded)

        #expect(store.writes == vector.writes)
        #expect(store.metadata == vector.after)
        #expect(random.remaining == 0)
        // Upgraded: the next unlock verifies in format v2 and asks for nothing more.
        let again = try #require(try PassphraseUnlock.unlock(passphrase: passphrase, account: AccountMetadata(userId: userId, metadata: store.metadata)).unlocked)
        #expect(again.followUp.legacyKeyCheckUpgrade == nil)
        #expect(again.keys.bytes.hex == vector.masterKeyHex)
    }

    @Test(arguments: ["recovery-kit-first", "recovery-kit-replace"])
    func recoveryKitWritesTheWebsPatch(name: String) async throws {
        let vector = vectors.procedure(name)
        let userId = uuid(vector.userId)
        let store = FakeAccountStore(userId: userId, metadata: vector.before)
        let random = FixedRandomQueue(hex: vector.randomHex)

        let kit = try await RecoveryKit.prepare(
            keys: vector.masterKey,
            userId: userId,
            replacingExisting: try #require(vector.replace as Bool?),
            reader: store,
            now: isoDate(try #require(vector.now)),
            random: random.random
        )
        #expect(kit.recoveryKeyText == vector.recoveryKeyText)
        #expect(store.writes.isEmpty, "nothing is written until the key is confirmed")
        try await kit.commit(store: store)

        #expect(store.writes == vector.writes)
        #expect(store.metadata == vector.after)
        #expect(random.remaining == 0)
    }

    @Test func recoveryResetWritesTheWebsPatch() async throws {
        let vector = vectors.procedure("recovery-reset")
        let userId = uuid(vector.userId)
        let store = FakeAccountStore(userId: userId, metadata: vector.before)
        let random = FixedRandomQueue(hex: vector.randomHex)

        let outcome = try await RecoveryUnlock.unlock(
            recoveryKeyText: vector.recoveryKey,
            cached: AccountMetadata(userId: userId, metadata: vector.before),
            reader: store,
            random: random.random
        )
        let pending = try #require(outcome.pending)
        let keys = try await pending.setPassphrase(try #require(vector.newPassphrase), store: store)

        #expect(keys.bytes.hex == vector.masterKeyHex)
        #expect(store.writes == vector.writes)
        #expect(store.metadata == vector.after)
        #expect(random.remaining == 0)
    }

    @Test func accountSetupWritesTheWebsPatch() async throws {
        let vector = vectors.procedure("setup")
        let userId = uuid(vector.userId)
        let store = FakeAccountStore(userId: userId, metadata: vector.before)
        let random = FixedRandomQueue(hex: vector.randomHex)

        let setup = try AccountSetup.prepare(
            passphrase: try #require(vector.passphrase),
            userId: userId,
            now: isoDate(try #require(vector.now)),
            random: random.random
        )
        #expect(await setup.recoveryKeyText == vector.recoveryKeyText)
        #expect(store.writes.isEmpty, "nothing is written until the key is confirmed")
        #expect(store.readCount == 0)
        let keys = try await setup.commit(store: store)

        #expect(keys.bytes.hex == vector.masterKeyHex)
        #expect(store.writes == vector.writes)
        #expect(store.metadata == vector.after)
        #expect(random.remaining == 0)
        #expect(store.writes.first.map { Set($0.keys) } == ["encryption_salt", "encryption_key_check", "encryption_key_check_iv", "encryption_key_check_version", "encryption_version", "vault"])
    }

    @Test func webProceduresMoveTheVersionsAsTheContractSays() throws {
        // What the vectors say about the web, so a change there is seen here.
        let migrated = try #require(VaultMetadata.read(vectors.procedure("migration").after["vault"]).vault)
        #expect(migrated.wrapVersion == 1)
        #expect(migrated.keyCheckVersion == 1)
        #expect(migrated.recoveryWrap == nil)

        let firstKit = try #require(VaultMetadata.read(vectors.procedure("recovery-kit-first").after["vault"]).vault)
        #expect(firstKit.recoveryWrap?.recoveryVersion == 1)
        #expect(firstKit.wrapVersion == 1)
        let secondKit = try #require(VaultMetadata.read(vectors.procedure("recovery-kit-replace").after["vault"]).vault)
        #expect(secondKit.recoveryWrap?.recoveryVersion == 2)
        #expect(secondKit.recoveryWrap?.wrappedKey != firstKit.recoveryWrap?.wrappedKey)

        let reset = vectors.procedure("recovery-reset")
        let rewrapped = try #require(VaultMetadata.read(reset.after["vault"]).vault)
        #expect(rewrapped.wrapVersion == 2)
        #expect(rewrapped.keyCheckVersion == 2)
        #expect(rewrapped.recoveryWrap == secondKit.recoveryWrap)
        #expect(rewrapped.migratedAt == migrated.migratedAt)
        #expect(reset.after["encryption_key_check"] != reset.before["encryption_key_check"])

        let setup = vectors.procedure("setup")
        let created = try #require(VaultMetadata.read(setup.after["vault"]).vault)
        #expect(created.wrapVersion == 1)
        #expect(created.keyCheckVersion == 1)
        #expect(created.recoveryWrap?.recoveryVersion == 1)
        #expect(setup.after["encryption_version"] == .integer(1))
    }
}
