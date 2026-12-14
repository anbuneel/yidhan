import Foundation
import Supabase
import Testing
@testable import YidhanCore
@testable import YidhanSupabase

// 169-1: what the Swift store writes, for the web to open.
//
// `Fixtures/swift-store-vectors.json` holds three accounts as the fake server held them
// after the real AppSession and the real Supabase store wrote to them: a migration, a
// key-check upgrade followed by a migration, and a recovery re-wrap. The Vitest file
// `src/lib/__tests__/swiftStoreVectors.test.ts` runs the web's own unlock code over
// each one.
//
// The writes use the system random source, so the file is not byte-stable. Rewrite it
// with `YIDHAN_WRITE_STORE_VECTORS=1 swift test --filter StoreVectorTests`. Without the
// variable, this test checks that the committed file still opens here.

private let fileURL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("Fixtures/swift-store-vectors.json")

private let newPassphrase = "Fake ios passphrase 05"

@MainActor
@Suite("Swift store vectors")
struct StoreVectorTests {
    static let names = ["migrated-by-ios", "key-check-upgraded-and-migrated-by-ios", "rewrapped-by-ios"]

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
            let metadata = try #require(recorder.server.metadata(userId: account.userId))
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
        let metadata = try #require(recorder.server.metadata(userId: reset.userId))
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

        return .object([
            "about": .string("Accounts as the fake auth server held them after the iOS AppSession and SupabaseMetadataStore wrote to them (169-1). Every value is fake. Written by StoreVectorTests.swift."),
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
        #expect(accounts.count == 3)
        #expect(accounts.compactMap { $0.objectValue?["writes"] } == [.integer(1), .integer(2), .integer(1)])
    }
}
