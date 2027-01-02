import Foundation
import Supabase
import Testing
@testable import YidhanCore
@testable import YidhanSupabase

// 169-1: what the Swift store writes, for the web to open.
//
// `tests/contract-fixtures/swift-store-vectors.json` holds five accounts as the fake server held them
// after the real AppSession and the real Supabase store wrote to them: a migration, a
// key-check upgrade followed by a migration, a recovery re-wrap, (169-5) a new
// account set up on the phone from nothing, and (item 185) one set up with the six suggested
// words and no recovery key. The Vitest file
// `src/lib/__tests__/swiftStoreVectors.test.ts` runs the web's own unlock code over
// each one.
//
// The writes use the system random source, so the file is not byte-stable. Rewrite it
// with `YIDHAN_WRITE_STORE_VECTORS=1 swift test --filter StoreVectorTests`. Without the
// variable, this test checks that the committed file still opens here.

private let fileURL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent() // YidhanSupabaseTests
    .deletingLastPathComponent() // Tests
    .deletingLastPathComponent() // YidhanCore
    .deletingLastPathComponent() // ios
    .deletingLastPathComponent() // the repo root
    .appendingPathComponent("tests/contract-fixtures/swift-store-vectors.json")

private let newPassphrase = "Fake ios passphrase 05"

@MainActor
@Suite("Swift store vectors", .serialized)
struct StoreVectorTests {
    static let names = ["migrated-by-ios", "key-check-upgraded-and-migrated-by-ios", "rewrapped-by-ios", "set-up-by-ios", "set-up-by-ios-without-recovery-key"]

    /// Runs the three flows and returns the file's contents.
    private func build() async throws -> JSONValue {
        var accounts: [JSONValue] = []

        for (name, vector) in [("migrated-by-ios", "unmigrated"), ("key-check-upgraded-and-migrated-by-ios", "unmigrated-v1-key-check")] {
            let account = VectorAccounts.named(vector)
            let recorder = Recorder(policy: MetadataWritePolicy())
            let session = await WriteSession.signedIn(account, recorder: recorder)
            await session.unlock(passphrase: account.rightPassphrase)
            await session.followUpsFinished()
            #expect(recorder.violations.isEmpty)
            let metadata = try #require(recorder.server.records(userId: account.userId))
            accounts.append(.object([
                "name": .string(name),
                "from": .string(vector),
                "userId": .string(account.userId),
                "passphrase": .string(account.rightPassphrase),
                "masterKeyHex": .string(try #require(account.masterKeyHex)),
                "writes": .integer(recorder.writes.count),
                "metadata": .object(metadata),
            ]))
        }

        let reset = VectorProcedures.named("recovery-reset")
        let recorder = Recorder(policy: MetadataWritePolicy())
        let session = await WriteSession.inRecovery(recorder: recorder)
        await session.saveNewPassphrase(newPassphrase, confirmation: newPassphrase)
        #expect(session.screen == .unlocked)
        let metadata = try #require(recorder.server.records(userId: reset.userId))
        accounts.append(.object([
            "name": .string("rewrapped-by-ios"),
            "from": .string("recovery-reset"),
            "userId": .string(reset.userId),
            "passphrase": .string(newPassphrase),
            "oldPassphrase": .string(try #require(reset.oldPassphrase)),
            "recoveryKeyText": .string(try #require(reset.recoveryKeyText)),
            "masterKeyHex": .string(reset.masterKeyHex),
            "writes": .integer(recorder.writes.count),
            "metadata": .object(metadata),
        ]))

        // 169-5: a new account set up on the phone, from nothing: no salt, no vault.
        let setupRecorder = Recorder(policy: MetadataWritePolicy(allowsSetup: true))
        let newUserId = "0b1e5e75-0000-4000-8000-000000001695"
        let setupPassphrase = "Fake setup passphrase 169"
        setupRecorder.server.add(FakeSupabaseServer.Account(
            email: "new-reader@example.invalid", password: VectorAccounts.password, userId: newUserId,
            metadata: [:]
        ))
        let setupSession = AppSession(gateway: setupRecorder.gateway())
        await setupSession.start()
        await setupSession.signIn(email: "new-reader@example.invalid", password: VectorAccounts.password)
        await setupSession.prepareSetup(passphrase: setupPassphrase, confirmation: setupPassphrase)
        let setupKey = try #require(setupSession.setupRecoveryKey)
        setupSession.recoveryKeySaved()
        await setupSession.saveSetup(typedRecoveryKey: setupKey)
        #expect(setupSession.screen == .unlocked)
        #expect(setupRecorder.violations.isEmpty)
        // A newer app adds a field this build does not know, as the other accounts have.
        setupRecorder.server.changeRecords(userId: newUserId) { $0["some_future_field"] = .object(["kept": .bool(true)]) }
        accounts.append(.object([
            "name": .string("set-up-by-ios"),
            "from": .string("no salt and no vault"),
            "userId": .string(newUserId),
            "passphrase": .string(setupPassphrase),
            "recoveryKeyText": .string(setupKey),
            "masterKeyHex": .string(hex(try #require(setupSession.keyHolder.keys))),
            "writes": .integer(setupRecorder.writes.count),
            "metadata": .object(try #require(setupRecorder.server.records(userId: newUserId))),
        ]))

        // Item 185: the six suggested words, two typed back, and no recovery key.
        let wordsRecorder = Recorder(policy: MetadataWritePolicy(allowsSetup: true))
        let wordsUserId = "0b1e5e75-0000-4000-8000-000000000185"
        wordsRecorder.server.add(FakeSupabaseServer.Account(
            email: "words-reader@example.invalid", password: VectorAccounts.password, userId: wordsUserId,
            metadata: [:]
        ))
        let wordsSession = AppSession(gateway: wordsRecorder.gateway())
        await wordsSession.start()
        await wordsSession.signIn(email: "words-reader@example.invalid", password: VectorAccounts.password)
        wordsSession.showSetupSuggestion()
        let suggestion = try #require(wordsSession.setupSuggestion)
        await wordsSession.prepareSetupWithSuggestion()
        let words = suggestion.split(separator: "-").map(String.init)
        await wordsSession.saveSetup(typedWords: try #require(wordsSession.setupWordPositions).map { words[$0] })
        #expect(wordsSession.screen == .unlocked)
        #expect(wordsRecorder.violations.isEmpty)
        wordsRecorder.server.changeRecords(userId: wordsUserId) { $0["some_future_field"] = .object(["kept": .bool(true)]) }
        accounts.append(.object([
            "name": .string("set-up-by-ios-without-recovery-key"),
            "from": .string("no salt and no vault"),
            "userId": .string(wordsUserId),
            "passphrase": .string(suggestion),
            "masterKeyHex": .string(hex(try #require(wordsSession.keyHolder.keys))),
            "writes": .integer(wordsRecorder.writes.count),
            "metadata": .object(try #require(wordsRecorder.server.records(userId: wordsUserId))),
        ]))

        return .object([
            "about": .string("Accounts as the fake auth server held them after the iOS AppSession and SupabaseMetadataStore wrote to them (169-1, and 169-5 for set-up-by-ios, item 185 for the one without a recovery key). Every value is fake. Written by StoreVectorTests.swift."),
            "accounts": .array(accounts),
        ])
    }

    @Test func theCommittedFileOpensInSwift() async throws {
        if ProcessInfo.processInfo.environment["YIDHAN_WRITE_STORE_VECTORS"] == "1" {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            var data = try encoder.encode(try await build())
            data.append(0x0A)
            try data.write(to: fileURL)
        }

        let file = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: fileURL))
        let accounts = try #require(file.objectValue?["accounts"].flatMap { value -> [JSONValue]? in
            if case .array(let items) = value { return items }
            return nil
        })
        #expect(accounts.compactMap { $0.objectValue?["name"]?.stringValue } == Self.names)

        for entry in accounts {
            let object = try #require(entry.objectValue)
            let name = try #require(object["name"]?.stringValue)
            let account = AccountMetadata(
                userId: try #require(object["userId"]?.stringValue.flatMap(LowercaseUUID.init)),
                metadata: try #require(object["metadata"]?.objectValue)
            )
            let passphrase = try #require(object["passphrase"]?.stringValue)
            #expect(unlockPath(passphrase, account) == .vault, "\(name)")
            if let old = object["oldPassphrase"]?.stringValue {
                #expect(unlockPath(old, account) == nil, "\(name)")
            }
            if let text = object["recoveryKeyText"]?.stringValue {
                #expect(await recoveryKeyOpens(text, account), "\(name)")
            }
            #expect(KeyCheckFormat.ofLegacyKeyCheck(stored: account.metadata["encryption_key_check_version"]) == .current, "\(name)")
            #expect(account.metadata["some_future_field"] != nil, "\(name)")
        }
    }

    @Test func aFreshBuildOpensTheSameWay() async throws {
        // The flows behind the file still run and still produce accounts that open.
        guard case .array(let accounts)? = try await build().objectValue?["accounts"] else {
            Issue.record("no accounts")
            return
        }
        #expect(accounts.count == 5)
        #expect(accounts.compactMap { $0.objectValue?["writes"] } == [.integer(1), .integer(2), .integer(1), .integer(1), .integer(1)])
    }
}
