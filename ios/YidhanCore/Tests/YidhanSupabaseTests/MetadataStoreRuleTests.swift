import Foundation
import Supabase
import Testing
@testable import YidhanCore
@testable import YidhanSupabase

// 169-1: the store's own rules, each checked at the wire with a patch a buggy procedure
// might send. In every case nothing is written and the server keeps what it had.

@MainActor
@Suite("Metadata store: the write rules")
struct MetadataStoreRuleTests {
    private func signedInStore(
        _ account: FakeSupabaseServer.Account,
        mayWrite: @escaping @Sendable () async -> Bool = { true }
    ) async throws -> (Recorder, any AccountMetadataStore) {
        let recorder = Recorder(policy: MetadataWritePolicy())
        recorder.server.add(account)
        let gateway = recorder.gateway()
        _ = try await gateway.signIn(email: account.email, password: account.password)
        let made = gateway.metadataStore(for: LowercaseUUID(account.userId)!, mayWrite: mayWrite)
        let store = try #require(made)
        return (recorder, store)
    }

    private func vectorAccount(_ name: String) -> FakeSupabaseServer.Account {
        let account = VectorAccounts.named(name)
        return FakeSupabaseServer.Account(email: account.email, password: VectorAccounts.password, userId: account.userId, metadata: account.metadata)
    }

    private let migratedVault = VectorProcedures.named("migration").writes[0]["vault"]!

    @Test func aWriteWithoutAReadFirstIsRefused() async throws {
        let (recorder, store) = try await signedInStore(vectorAccount("unmigrated"))
        await #expect(throws: MetadataStoreRefusal.noReadBeforeWrite) {
            try await store.writeMetadata(["vault": migratedVault])
        }
        #expect(recorder.writes.isEmpty)
    }

    @Test func oneReadAllowsOneWrite() async throws {
        let (recorder, store) = try await signedInStore(vectorAccount("unmigrated"))
        _ = try await store.readAccount()
        try await store.writeMetadata(["vault": migratedVault])
        await #expect(throws: MetadataStoreRefusal.noReadBeforeWrite) {
            try await store.writeMetadata(["vault": migratedVault])
        }
        #expect(recorder.writes.count == 1)
    }

    @Test(arguments: ["encryption_salt", "encryption_version", "email", "some_future_field"])
    func aFieldNoProcedureWritesIsRefused(field: String) async throws {
        let account = vectorAccount("unmigrated")
        let (recorder, store) = try await signedInStore(account)
        _ = try await store.readAccount()
        await #expect(throws: MetadataStoreRefusal.fieldNotWritable) {
            try await store.writeMetadata(["vault": migratedVault, field: .string("fake")])
        }
        #expect(recorder.writes.isEmpty)
        #expect(sameBytes(recorder.server.metadata(userId: account.userId), account.metadata))
    }

    @Test func aFieldChangedSinceTheProcedureReadStopsTheWrite() async throws {
        let account = vectorAccount("unmigrated")
        let (recorder, store) = try await signedInStore(account)
        _ = try await store.readAccount()
        recorder.server.changeMetadata(afterSkippingReads: 0, userId: account.userId) { $0["encryption_key_check_iv"] = .string("AAAAAAAAAAAAAAAA") }
        await #expect(throws: VaultProcedureError.changedElsewhere) {
            try await store.writeMetadata(["encryption_key_check_iv": .string("BBBBBBBBBBBBBBBB")])
        }
        #expect(recorder.writes.isEmpty)
    }

    @Test func aChangeToAFieldThePatchDoesNotTouchDoesNotStopIt() async throws {
        let account = vectorAccount("unmigrated")
        let (recorder, store) = try await signedInStore(account)
        _ = try await store.readAccount()
        recorder.server.changeMetadata(afterSkippingReads: 0, userId: account.userId) { $0["some_future_field"] = .string("changed elsewhere") }
        try await store.writeMetadata(["vault": migratedVault])
        let after = try #require(recorder.server.metadata(userId: account.userId))
        // The other device's change survives the write.
        #expect(after["some_future_field"] == .string("changed elsewhere"))
    }

    @Test(arguments: ["unsupported-vault-valid-legacy", "malformed-vault-valid-legacy", "non-object-vault-valid-legacy"])
    func aVaultThisBuildCannotReadIsNeverWrittenOver(name: String) async throws {
        let account = vectorAccount(name)
        let (recorder, store) = try await signedInStore(account)
        _ = try await store.readAccount()
        await #expect(throws: VaultProcedureError.unreadableStoredValue) {
            try await store.writeMetadata(["vault": migratedVault])
        }
        #expect(recorder.writes.isEmpty)
        #expect(sameBytes(recorder.server.metadata(userId: account.userId), account.metadata))
    }

    @Test(arguments: ["migrated-unsupported-recovery-wrap", "migrated-malformed-recovery-wrap"])
    func aRecoveryWrapThisBuildCannotReadIsNeverWrittenOver(name: String) async throws {
        let account = vectorAccount(name)
        let (recorder, store) = try await signedInStore(account)
        let read = try await store.readAccount()
        var vault = try #require(read.metadata["vault"]?.objectValue)
        // A patch that drops it, and one that replaces it with a valid-looking wrap.
        vault["recoveryWrap"] = nil
        await #expect(throws: VaultProcedureError.unreadableStoredValue) {
            try await store.writeMetadata(["vault": .object(vault)])
        }
        _ = try await store.readAccount()
        let validWrap = try #require(VectorProcedures.recoveryAccount.metadata["vault"]?.objectValue?["recoveryWrap"])
        vault["recoveryWrap"] = validWrap
        await #expect(throws: VaultProcedureError.unreadableStoredValue) {
            try await store.writeMetadata(["vault": .object(vault)])
        }
        #expect(recorder.writes.isEmpty)
        #expect(sameBytes(recorder.server.metadata(userId: account.userId), account.metadata))
    }

    @Test func anUnknownVaultFieldIsNeverDropped() async throws {
        let account = VectorProcedures.recoveryAccount
        let (recorder, store) = try await signedInStore(account)
        let read = try await store.readAccount()
        var vault = try #require(read.metadata["vault"]?.objectValue)
        #expect(vault["futureField"] != nil)
        vault["futureField"] = nil
        await #expect(throws: MetadataStoreRefusal.unknownFieldDropped) {
            try await store.writeMetadata(["vault": .object(vault)])
        }
        #expect(recorder.writes.isEmpty)
        #expect(sameBytes(recorder.server.metadata(userId: account.userId), account.metadata))
    }

    @Test func anIncompleteVaultIsNeverWritten() async throws {
        let account = vectorAccount("unmigrated")
        let (recorder, store) = try await signedInStore(account)
        _ = try await store.readAccount()
        var vault = try #require(migratedVault.objectValue)
        vault["wrappedKey"] = nil
        await #expect(throws: MetadataStoreRefusal.incompleteVault) {
            try await store.writeMetadata(["vault": .object(vault)])
        }
        #expect(recorder.writes.isEmpty)
    }

    @Test func aWriteTheReadBackDoesNotShowIsReported() async throws {
        let account = vectorAccount("unmigrated")
        let (recorder, store) = try await signedInStore(account)
        recorder.server.scriptWrites(.acknowledgeWithoutApplying)
        _ = try await store.readAccount()
        await #expect(throws: VaultProcedureError.notPersisted) {
            try await store.writeMetadata(["vault": migratedVault])
        }
        #expect(sameBytes(recorder.server.metadata(userId: account.userId), account.metadata))
    }

    @Test func noWriteGoesOutOnceTheSessionSaysStop() async throws {
        let account = vectorAccount("unmigrated")
        let (recorder, store) = try await signedInStore(account, mayWrite: { false })
        _ = try await store.readAccount()
        await #expect(throws: VaultProcedureError.discarded) {
            try await store.writeMetadata(["vault": migratedVault])
        }
        #expect(recorder.writes.isEmpty)
    }

    @Test func aStoreForOneUserRefusesToReadAnother() async throws {
        let recorder = Recorder(policy: MetadataWritePolicy())
        let account = vectorAccount("unmigrated")
        recorder.server.add(account)
        let gateway = recorder.gateway()
        _ = try await gateway.signIn(email: account.email, password: account.password)
        let other = try #require(LowercaseUUID("99999999-9999-4999-8999-999999999999"))
        let made = gateway.metadataStore(for: other, mayWrite: { true })
        let store = try #require(made)
        await #expect(throws: VaultProcedureError.accountChanged) {
            _ = try await store.readAccount()
        }
        #expect(recorder.writes.isEmpty)
    }

    @Test func theWriteBodyIsThePatchAndNothingElse() async throws {
        let account = vectorAccount("unmigrated")
        let (recorder, store) = try await signedInStore(account)
        _ = try await store.readAccount()
        try await store.writeMetadata(["vault": migratedVault])
        let write = try #require(recorder.writes.first)
        let body = try JSONDecoder().decode(JSONValue.self, from: write.body)
        #expect(SupabaseMetadataStore.storedEqual(body, .object(["data": .object(["vault": migratedVault])])))
    }

    @Test func storedEqualityIsByteForByte() {
        #expect(!SupabaseMetadataStore.storedEqual(.string("caf\u{E9}"), .string("cafe\u{301}")))
        #expect(SupabaseMetadataStore.storedEqual(.integer(1), .double(1)))
        #expect(!SupabaseMetadataStore.storedEqual(.integer(1), .string("1")))
        #expect(!SupabaseMetadataStore.storedEqual(nil, .null))
        #expect(!SupabaseMetadataStore.storedEqual(.object(["a": .null]), .object([:])))
    }
}
