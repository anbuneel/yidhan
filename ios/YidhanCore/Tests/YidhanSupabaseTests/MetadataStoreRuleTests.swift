import Foundation
import Supabase
import Testing
@testable import YidhanCore
@testable import YidhanSupabase

// The store's own rules, each checked at the wire with a patch a buggy procedure might send,
// and what the server's table does to a write that lost to another device. In every case the
// server keeps what it had. The reader and the marker have their own suite below.

@MainActor
@Suite("Metadata store: the write rules")
struct MetadataStoreRuleTests {
    private func signedInStore(
        _ account: FakeSupabaseServer.Account,
        setup: Bool = false,
        mayWrite: @escaping @Sendable () async -> Bool = { true }
    ) async throws -> (Recorder, any AccountMetadataStore) {
        let recorder = Recorder(policy: MetadataWritePolicy(allowsSetup: setup))
        recorder.server.add(account)
        let gateway = recorder.gateway()
        _ = try await gateway.signIn(email: account.email, password: account.password)
        let userId = LowercaseUUID(account.userId)!
        let made = setup ? gateway.accountSetupStore(for: userId, mayWrite: mayWrite) : gateway.metadataStore(for: userId, mayWrite: mayWrite)
        return (recorder, try #require(made))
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
        #expect(sameBytes(recorder.server.records(userId: account.userId), account.metadata))
    }

    private let iv: [String: JSONValue] = ["encryption_key_check_iv": .string("BBBBBBBBBBBBBBBB")]

    /// Also a change to a field this write leaves alone: the revision covers the whole row.
    @Test(arguments: ["encryption_key_check_iv", "some_future_field"])
    func aWriteByAnotherDeviceSinceTheReadStopsThisOneAndStays(field: String) async throws {
        let account = vectorAccount("unmigrated")
        let (recorder, store) = try await signedInStore(account)
        _ = try await store.readAccount()
        recorder.server.changeRecords(userId: account.userId) { $0[field] = .string("AAAAAAAAAAAAAAAA") }
        let theirs = recorder.server.records(userId: account.userId)
        await #expect(throws: VaultProcedureError.changedElsewhere) { try await store.writeMetadata(iv) }
        // Sent once, never again by itself, and nothing was written over the other device.
        #expect(recorder.writes.count == 1)
        #expect(sameBytes(recorder.server.records(userId: account.userId), theirs))
        // From a new read it goes, and keeps the other device's change.
        _ = try await store.readAccount()
        try await store.writeMetadata(iv)
        #expect(sameBytes(recorder.server.records(userId: account.userId), theirs!.merging(iv) { $1 }))
    }

    @Test func twoDevicesThatReadTheSameRowCannotBothWriteIt() async throws {
        let account = vectorAccount("migrated")
        let (recorder, store) = try await signedInStore(account)
        let other = recorder.gateway()
        _ = try await other.signIn(email: account.email, password: account.password)
        let elsewhere = other.metadataStore(for: LowercaseUUID(account.userId)!, mayWrite: { true })!
        _ = try await store.readAccount()
        _ = try await elsewhere.readAccount()
        try await elsewhere.writeMetadata(["encryption_key_check_iv": .string("AAAAAAAAAAAAAAAA")])
        await #expect(throws: VaultProcedureError.changedElsewhere) { try await store.writeMetadata(iv) }
        #expect(recorder.server.records(userId: account.userId)?["encryption_key_check_iv"] == .string("AAAAAAAAAAAAAAAA"))
        #expect(recorder.server.revision(userId: account.userId) == 2)
    }

    // MARK: A lost answer

    /// The answer says that no row matched, because the first copy of this same request had
    /// already moved the revision, or set the account up.
    @Test func aWriteThatWasSentTwiceOnTheWayIsThisDevicesOwnAndIsNotSentAgain() async throws {
        let account = vectorAccount("migrated")
        let (recorder, store) = try await signedInStore(account)
        recorder.server.scriptWrites(.applyThenSendAgain)
        _ = try await store.readAccount()
        try await store.writeMetadata(iv)
        #expect(recorder.writes.count == 1)
        #expect(recorder.server.revision(userId: account.userId) == 2)

        let new = vectorAccount("no-salt")
        let (setupRecorder, setupStore) = try await signedInStore(new, setup: true)
        setupRecorder.server.scriptWrites(.applyThenSendAgain)
        _ = try await setupStore.readAccount()
        try await setupStore.writeMetadata(setupFields)
        #expect(setupRecorder.writes.count == 1)
        #expect(sameBytes(setupRecorder.server.records(userId: new.userId), setupFields))
    }

    @Test func aWriteWithNoAnswerIsNeitherSavedNorNothing() async throws {
        let (recorder, store) = try await signedInStore(vectorAccount("migrated"))
        recorder.server.scriptWrites(.applyThenLose(URLError(.networkConnectionLost)), .matchNoRow)
        _ = try await store.readAccount()
        await #expect(throws: VaultProcedureError.notPersisted) { try await store.writeMetadata(iv) }
        // No row back, and what is there now cannot be read.
        _ = try await store.readAccount()
        recorder.server.failAccountRead(afterSkipping: 0, with: URLError(.timedOut))
        await #expect(throws: VaultProcedureError.notPersisted) { try await store.writeMetadata(["encryption_key_check_iv": .string("CCCCCCCCCCCCCCCC")]) }
        #expect(recorder.writes.count == 2)
    }

    // MARK: Setup

    private let setupFields: [String: JSONValue] = ["encryption_salt": .string("AAAAAAAAAAAAAAAAAAAAAA=="), "encryption_version": .integer(1)]

    @Test func aSetupThatAnotherDeviceWasFirstToDoWritesNothingOverIt() async throws {
        let theirs = VectorAccounts.named("migrated").metadata
        let new = vectorAccount("no-salt")
        // The primary key refuses the insert: 23505.
        let (recorder, store) = try await signedInStore(new, setup: true)
        _ = try await store.readAccount()
        recorder.server.changeRecords(userId: new.userId) { $0 = theirs }
        await #expect(throws: VaultProcedureError.alreadySetUp) { try await store.writeMetadata(setupFields) }
        #expect(sameBytes(recorder.server.records(userId: new.userId), theirs))
        // The next read shows the row, so nothing is sent at all.
        _ = try await store.readAccount()
        await #expect(throws: VaultProcedureError.alreadySetUp) { try await store.writeMetadata(setupFields) }
        #expect(recorder.writes.count == 1)
    }

    @Test func aSetupAfterAnOldAppMadeAKeyIsRefusedByTheDatabase() async throws {
        let new = vectorAccount("no-salt")
        let (recorder, store) = try await signedInStore(new, setup: true)
        _ = try await store.readAccount()
        // The insert trigger refuses it: 23514.
        recorder.server.setUserMetadata(VectorAccounts.named("migrated").metadata, userId: new.userId)
        await #expect(throws: AuthGatewayError.keyNotInTable) { try await store.writeMetadata(setupFields) }
        #expect(recorder.writes.count == 1)
        #expect(recorder.server.records(userId: new.userId) == nil)
        await #expect(throws: AuthGatewayError.keyNotInTable) { _ = try await store.readAccount() }
    }

    @Test func noProcedureButSetupMakesTheRow() async throws {
        let (recorder, store) = try await signedInStore(vectorAccount("no-salt"))
        _ = try await store.readAccount()
        await #expect(throws: VaultProcedureError.notReady) { try await store.writeMetadata(["vault": migratedVault]) }
        #expect(recorder.writes.isEmpty)
    }

    // MARK: What this build cannot read

    @Test(arguments: ["unsupported-vault-valid-legacy", "malformed-vault-valid-legacy", "non-object-vault-valid-legacy"])
    func aVaultThisBuildCannotReadIsNeverWrittenOver(name: String) async throws {
        let account = vectorAccount(name)
        let (recorder, store) = try await signedInStore(account)
        _ = try await store.readAccount()
        await #expect(throws: VaultProcedureError.unreadableStoredValue) {
            try await store.writeMetadata(["vault": migratedVault])
        }
        #expect(recorder.writes.isEmpty)
        #expect(sameBytes(recorder.server.records(userId: account.userId), account.metadata))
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
        #expect(sameBytes(recorder.server.records(userId: account.userId), account.metadata))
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
        #expect(sameBytes(recorder.server.records(userId: account.userId), account.metadata))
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

    /// The whole row with the patch over it, unknown fields included, and the next revision.
    /// The address names the revision that was read.
    @Test func anUpdateSendsTheWholeRowAndNamesTheRevisionItRead() async throws {
        let account = vectorAccount("unmigrated")
        let (recorder, store) = try await signedInStore(account)
        _ = try await store.readAccount()
        try await store.writeMetadata(["vault": migratedVault])
        let row = "/rest/v1/account_vaults?"
        #expect(recorder.requests.map(\.address) == [
            "POST /auth/v1/token?grant_type=password",
            "GET \(row)select=user_id,data,revision&user_id=eq.\(account.userId)",
            // The answer is the row as written, so nothing is read again.
            "PATCH \(row)revision=eq.1&select=user_id,data,revision&user_id=eq.\(account.userId)",
        ])
        let body = try JSONDecoder().decode(JSONValue.self, from: try #require(recorder.writes.first).body)
        let data = account.metadata.merging(["vault": migratedVault]) { $1 }
        #expect(SupabaseMetadataStore.storedEqual(body, .object(["data": .object(data), "revision": .integer(2)])))
    }

    /// A client may send neither the user's id nor a revision.
    @Test func aSetupSendsTheDataAlone() async throws {
        let (recorder, store) = try await signedInStore(vectorAccount("no-salt"), setup: true)
        _ = try await store.readAccount()
        try await store.writeMetadata(setupFields)
        let write = try #require(recorder.writes.first)
        #expect(write.address == "POST /rest/v1/account_vaults?select=user_id,data,revision")
        let body = try JSONDecoder().decode(JSONValue.self, from: write.body)
        #expect(SupabaseMetadataStore.storedEqual(body, .object(["data": .object(setupFields)])))
    }

    /// The server's own words never travel.
    @Test func aRefusedWriteIsAnErrorWithoutTheServersText() async throws {
        let account = vectorAccount("migrated")
        let (recorder, store) = try await signedInStore(account)
        for status in [400, 401, 403, 500, 503] {
            recorder.server.scriptWrites(.refuse(.json(status: status, ["code": .string("23514"), "message": .string("server detail")])))
            _ = try await store.readAccount()
            await #expect(throws: AuthGatewayError.server(message: "")) { try await store.writeMetadata(iv) }
        }
        #expect(sameBytes(recorder.server.records(userId: account.userId), account.metadata))
    }

    @Test func storedEqualityIsByteForByte() {
        #expect(!SupabaseMetadataStore.storedEqual(.string("caf\u{E9}"), .string("cafe\u{301}")))
        #expect(SupabaseMetadataStore.storedEqual(.integer(1), .double(1)))
        #expect(!SupabaseMetadataStore.storedEqual(.integer(1), .string("1")))
        #expect(!SupabaseMetadataStore.storedEqual(nil, .null))
        #expect(!SupabaseMetadataStore.storedEqual(.object(["a": .null]), .object([:])))
    }
}

/// Who has a key, and where (`client-contract.md`, "The vault table").
@MainActor
@Suite("Metadata reader and the marker for older apps")
struct MetadataReaderTests {
    private func signedIn(_ name: String, policy: any RequestPolicy = MetadataWritePolicy()) async throws -> (Recorder, SupabaseAuthGateway, VectorAccounts.Account) {
        let account = VectorAccounts.named(name)
        let recorder = Recorder(policy: policy)
        recorder.server.add(account)
        let gateway = recorder.gateway()
        _ = try await gateway.signIn(email: account.email, password: VectorAccounts.password)
        return (recorder, gateway, account)
    }

    private func answer(_ gateway: SupabaseAuthGateway) async -> String {
        do {
            return try await gateway.metadataReader.readAccount().metadata.isEmpty ? "not set up" : "set up"
        } catch {
            return "\(error)"
        }
    }

    private typealias Reply = FakeSupabaseServer.Reply

    @Test func noFailedReadSaysThatAnAccountIsNotSetUp() async throws {
        let (recorder, gateway, account) = try await signedIn("no-salt")
        #expect(await answer(gateway) == "not set up")
        #expect(recorder.requests.map(\.description) == ["POST /auth/v1/token?grant_type=password", "GET vault", "GET /auth/v1/user"])

        let noConnection = Reply.failure(URLError(.notConnectedToInternet))
        let failures: [(Reply, AuthGatewayError)] = [
            (noConnection, .network), (.failure(URLError(.timedOut)), .network),
            (.json(status: 500, [:]), .server(message: "")), (.json(status: 429, [:]), .server(message: "")),
            // An answer that is neither rows nor a user.
            (.json(status: 200, [:]), .server(message: "")), (.response(status: 200, data: Data("[7]".utf8)), .server(message: "")),
        ]
        for (reply, expected) in failures {
            recorder.server.scriptAccountReads(reply)
            #expect(await answer(gateway) == "\(expected)")
            recorder.server.scriptUserReads(reply)
            #expect(await answer(gateway) == "\(expected)")
        }
        // Another account answers, for either request.
        let someoneElse = "99999999-9999-4999-8999-999999999999"
        recorder.server.scriptUserReads(.json(status: 200, ["id": .string(someoneElse), "user_metadata": .object([:])]))
        #expect(await answer(gateway) == "\(VaultProcedureError.accountChanged)")
        let theirRow: JSONValue = .object([
            "user_id": .string(someoneElse), "data": .object(VectorAccounts.named("migrated").metadata), "revision": .integer(1),
        ])
        recorder.server.scriptAccountReads(.response(status: 200, data: try JSONEncoder().encode([theirRow])))
        #expect(await answer(gateway) == "\(VaultProcedureError.accountChanged)")
        recorder.server.setUserMetadata(["full_name": .string("Fake Reader")], userId: account.userId)
        #expect(await answer(gateway) == "not set up")
    }

    /// Whatever an old app or a lost setup left in `user_metadata`: it is a key somewhere.
    /// The database's insert trigger asks the same.
    @Test func aKeyInUserMetadataAloneIsNeitherSetUpNorANewAccount() async throws {
        let (recorder, gateway, account) = try await signedIn("no-salt")
        for metadata: [String: JSONValue] in [
            MovedMarker.fields, VectorAccounts.named("migrated").metadata, ["encryption_salt": .string("")], ["encryption_salt": .integer(7)],
            ["vault": .object(["version": .integer(2)])], ["vault": .bool(false)],
        ] {
            recorder.server.setUserMetadata(metadata, userId: account.userId)
            #expect(await answer(gateway) == "\(AuthGatewayError.keyNotInTable)")
        }
        recorder.server.setUserMetadata(["encryption_salt": .null, "vault": .null], userId: account.userId)
        #expect(await answer(gateway) == "not set up")
    }

    @Test func aRowThatDoesNotReadIsAnErrorAndNeverANewAccount() async throws {
        let (recorder, gateway, account) = try await signedIn("migrated")
        for bad: [String: JSONValue] in [
            [:], ["vault": account.metadata["vault"]!], account.metadata.merging(["encryption_salt": .string("")]) { $1 },
            account.metadata.merging(MovedMarker.fields) { $1 },
        ] {
            recorder.server.changeRecords(userId: account.userId) { $0 = bad }
            #expect(await answer(gateway) == "\(AuthGatewayError.server(message: ""))")
        }
        #expect(!recorder.requests.contains { $0.path == "/auth/v1/user" })
    }

    @Test func anAccountWithARowIsReadFromTheRowAloneWhateverUserMetadataSays() async throws {
        let (recorder, gateway, account) = try await signedIn("migrated")
        for metadata in [MovedMarker.fields, [:], VectorAccounts.named("rewrapped").metadata] {
            recorder.server.setUserMetadata(metadata, userId: account.userId)
            #expect(sameBytes(try await gateway.metadataReader.readAccount().metadata, account.metadata))
        }
        #expect(!recorder.requests.contains { $0.path == "/auth/v1/user" })
    }

    /// A new name and a sign-in with a provider rewrite `user_metadata`, not the row.
    @Test func aNewNameOrAnotherSignInMovesNeitherTheRowNorItsRevision() async throws {
        let (recorder, gateway, account) = try await signedIn("migrated")
        let store = gateway.metadataStore(for: LowercaseUUID(account.userId)!, mayWrite: { true })!
        _ = try await store.readAccount()
        recorder.server.setUserMetadata(["full_name": .string("Another Name")], userId: account.userId)
        _ = try await gateway.signIn(email: account.email, password: VectorAccounts.password)
        try await store.writeMetadata(["encryption_key_check_version": .integer(2)])
        #expect(recorder.server.revision(userId: account.userId) == 2)
    }

    // MARK: Refused sessions

    @Test(arguments: [403, 404])
    func aTableThatIsRefusedOrMissingEndsNoSession(status: Int) async throws {
        let (recorder, gateway, _) = try await signedIn("migrated")
        recorder.server.scriptAccountReads(.json(status: status, ["code": .string(status == 403 ? "42501" : "PGRST205")]))
        #expect(await answer(gateway) == "\(AuthGatewayError.server(message: ""))")
        #expect(recorder.requests.count == 2)
        #expect(await answer(gateway) == "set up")
    }

    /// The table trusts a token until it runs out. Only the auth server knows that the session
    /// was ended elsewhere, and it is asked when there is no row.
    @Test func aSessionEndedElsewhereReadsItsRowUntilTheTokenRunsOut() async throws {
        let (recorder, gateway, account) = try await signedIn("migrated")
        recorder.server.revokeAll(userId: account.userId)
        #expect(await answer(gateway) == "set up")
        recorder.server.expireTokens(userId: account.userId)
        #expect(await answer(gateway) == "\(AuthGatewayError.sessionRejected)")
        #expect(gateway.client.auth.currentSession == nil)

        let (newRecorder, newGateway, new) = try await signedIn("no-salt")
        newRecorder.server.revokeAll(userId: new.userId)
        #expect(await answer(newGateway) == "\(AuthGatewayError.sessionRejected)")
        #expect(newGateway.client.auth.currentSession == nil)
    }

    // MARK: The marker

    @Test func theMarkerGoesOnlyWhereNoKeyIsAndNeverFailsAloud() async throws {
        let (recorder, gateway, account) = try await signedIn("no-salt")
        let userId = LowercaseUUID(account.userId)!
        for stored: [String: JSONValue] in [MovedMarker.fields, VectorAccounts.named("migrated").metadata, ["vault": .object([:])]] {
            recorder.server.setUserMetadata(stored, userId: account.userId)
            await gateway.markMetadataMoved(for: userId)
            #expect(sameBytes(recorder.server.userMetadata(userId: account.userId), stored))
        }
        let name: [String: JSONValue] = ["full_name": .string("Fake Reader")]
        recorder.server.setUserMetadata(name, userId: account.userId)
        // Asked for another account than the one signed in.
        await gateway.markMetadataMoved(for: LowercaseUUID("99999999-9999-4999-8999-999999999999")!)
        // The question about the account failed, or was about someone else.
        recorder.server.scriptUserReads(
            .failure(URLError(.notConnectedToInternet)), .json(status: 500, [:]), .json(status: 200, [:]),
            .json(status: 200, ["id": .string("99999999-9999-4999-8999-999999999999")])
        )
        for _ in 0..<4 { await gateway.markMetadataMoved(for: userId) }
        #expect(recorder.markers == 0)
        recorder.server.scriptMarkers(.failure(URLError(.networkConnectionLost)), .json(status: 500, [:]))
        for _ in 0..<2 { await gateway.markMetadataMoved(for: userId) }
        #expect(sameBytes(recorder.server.userMetadata(userId: account.userId), name))
        await gateway.markMetadataMoved(for: userId)
        #expect(sameBytes(recorder.server.userMetadata(userId: account.userId), name.merging(MovedMarker.fields) { $1 }))
        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
        // Each write went out with the token that the question before it went out with.
        let pairs = zip(recorder.requests, recorder.requests.dropFirst()).filter { $1.isMetadataWrite }
        #expect(pairs.count == 3)
        #expect(pairs.allSatisfy { $0.path == "/auth/v1/user" && $0.headers["Authorization"] == $1.headers["Authorization"] })
    }

    /// Someone else signs in between the question and the write.
    @Test func theMarkerNeverLandsInTheNextAccount() async throws {
        let (recorder, gateway, account) = try await signedIn("no-salt")
        let other = VectorAccounts.named("migrated-other-user")
        recorder.server.add(other)
        recorder.server.setUserMetadata([:], userId: other.userId)
        let held = HeldReply()
        recorder.server.holdNextUserRead(held)
        let marking = Task { await gateway.markMetadataMoved(for: LowercaseUUID(account.userId)!) }
        await held.untilArrived()
        await gateway.signOut()
        _ = try await gateway.signIn(email: other.email, password: VectorAccounts.password)
        held.open()
        await marking.value
        #expect(recorder.server.userMetadata(userId: other.userId)?.isEmpty == true)
    }
}
