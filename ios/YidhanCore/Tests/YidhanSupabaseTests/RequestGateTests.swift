import Foundation
import Supabase
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// What goes out, and in which order, after an unlock without a connection
// (`client-contract.md`, "The first contact with the server"), through the real gateway and
// the recording client. The same cases as Android's `KeyRecordStorageTest.kt`. The Keychain
// is memory. Every key, passphrase and id is fake.

private let readAccount = "GET vault"

final class MemoryKeyRecordStorage: KeyRecordStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    func load() -> Data? { lock.withLock { data } }
    func save(_ data: Data) -> Bool { lock.withLock { self.data = data }; return true }
    func delete() -> Bool { lock.withLock { data = nil }; return true }
}

@MainActor
private final class OfflineApp {
    let account = VectorAccounts.named("migrated")
    let recorder = Recorder(policy: AnyRequestPolicy())
    let authStorage = InMemoryAuthStorage()
    let storage = MemoryKeyRecordStorage()
    let defaults = SuiteDefaults()
    let gateway: SupabaseAuthGateway
    private(set) var session: AppSession

    var userId: LowercaseUUID { LowercaseUUID(account.userId)! }
    var lines: [String] { recorder.requests.map(\.description) }

    init() {
        recorder.server.add(account)
        gateway = recorder.gateway(storage: authStorage)
        session = AppSession(gateway: nil)
    }

    private func makeSession() -> AppSession {
        AppSession(gateway: gateway, keyRecords: KeyRecordCopy(storage: storage, defaults: defaults.defaults))
    }

    func unlock() async {
        await session.unlock(passphrase: account.rightPassphrase)
        await session.followUpsFinished()
    }

    /// The app's process, started again. Nothing is unlocked.
    func launch(_ biometric: BiometricUnlock? = nil) async {
        session = makeSession()
        if let biometric { session.attachBiometric(biometric) }
        await session.start()
    }

    func signInAndUnlock(_ biometric: BiometricUnlock? = nil) async {
        await launch(biometric)
        await session.signIn(email: account.email, password: VectorAccounts.password)
        await unlock()
        #expect(session.screen == .unlocked)
    }

    /// Unlocked once with a connection, then started again and unlocked without one. The
    /// connection is back when this returns.
    func unlockOffline() async {
        await signInAndUnlock()
        recorder.server.fail(everyRequestWith: .notConnectedToInternet)
        await launch()
        await unlock()
        #expect(session.screen == .unlocked)
        #expect(session.unconfirmed != nil)
        recorder.server.fail(everyRequestWith: nil)
    }

    func noteServer() throws -> SupabaseNoteWriteServer {
        try SupabaseNoteWriteServer(client: gateway.client, configuration: recorder.configuration, urlSession: gateway.requests, userId: userId, testAccount: TestAccountSetting(userId: userId))
    }

    func letterServer() throws -> SupabaseLetterServer {
        try SupabaseLetterServer(client: gateway.client, configuration: recorder.configuration, urlSession: gateway.requests, userId: userId, testAccount: TestAccountSetting(userId: userId))
    }
}

/// The order counts here, not what is written.
private struct AnyRequestPolicy: RequestPolicy {
    func violation(_ request: RecordedRequest) -> String? { nil }
}

@MainActor
@Suite("After an unlock without a connection", .serialized)
struct RequestGateTests {
    private static let noteId = LowercaseUUID("c0000000-0000-4000-8000-000000000001")!

    /// Every kind of request the app makes, and none is left out of `GatedSession`
    /// (`GatedSessionSourceTests`).
    private static let kinds: [(name: String, ask: @MainActor (OfflineApp) async throws -> Void)] = [
        ("a pull", { _ = try await $0.noteServer().noteIdsPage(afterId: nil, limit: 10) }),
        ("a send", { try await $0.noteServer().deleteNote(id: RequestGateTests.noteId.value) }),
        ("a letter", { _ = try await $0.letterServer().letter(noteId: RequestGateTests.noteId) }),
        ("the library read", { _ = try await $0.gateway.notePuller!.pull(for: $0.userId) }),
        ("the export", { _ = try await $0.gateway.accountExport!.details(for: $0.userId) }),
        ("the schema version", { _ = try await $0.noteServer().readSchemaVersion() }),
        ("the deletion status", { _ = try await $0.gateway.accountDeletion!.deletionStatus(for: $0.userId) }),
        ("a deletion code", { try await $0.gateway.accountDeletion!.sendCode(for: $0.userId) }),
        ("an account write", {
            let store = $0.gateway.metadataStore(for: $0.userId, mayWrite: { true })!
            _ = try await store.readAccount()
            try await store.writeMetadata(["encryption_key_check_version": .integer(2)])
        }),
        ("the marker", { await $0.gateway.markMetadataMoved(for: $0.userId) }),
    ]

    @Test(arguments: [
        "a pull", "a send", "a letter", "the library read", "the export", "the schema version", "the deletion status", "a deletion code", "an account write", "the marker",
    ])
    func everyKindOfRequestFirstAsksAboutTheAccount(name: String) async throws {
        let app = OfflineApp()
        await app.unlockOffline()
        let before = app.lines.count
        // The fake server does not answer every kind. The order is what counts.
        let kind = try #require(Self.kinds.first { $0.name == name })
        try? await kind.ask(app)
        let lines = app.lines.dropFirst(before)
        #expect(lines.first == readAccount)
        #expect(lines.contains { $0 != readAccount })
        #expect(app.session.unconfirmed == nil)
        // Once is enough.
        let again = app.lines.count
        _ = try await app.noteServer().readSchemaVersion()
        #expect(app.lines.count - again == 1)
    }

    @Test func whileTheServerDoesNotAnswerAboutTheAccountNothingElseIsAsked() async throws {
        let app = OfflineApp()
        await app.unlockOffline()
        let before = app.lines.count
        app.recorder.server.scriptAccountReads(.failure(URLError(.timedOut)), .json(status: 500, [:]), .json(status: 429, [:]), .failure(URLError(.cannotFindHost)))
        let server = try app.noteServer()
        for _ in 0..<3 {
            // A queued change that meets this uses up no try.
            await #expect { _ = try await server.noteIdsPage(afterId: nil, limit: 10) } throws: { ($0 as? SyncFailure)?.isUnanswered == true }
        }
        // No answer about the database's version either, which leaves writes as they were.
        if case .offline = await server.readSchemaVersion() {} else { Issue.record("not offline") }
        #expect(app.lines.dropFirst(before).elementsEqual(Array(repeating: readAccount, count: 4)))
        #expect(app.session.screen == .unlocked)
    }

    @Test func noSocketOpensBeforeTheServerHasBeenAsked() async throws {
        let app = OfflineApp()
        await app.unlockOffline()
        app.recorder.server.scriptAccountReads(.failure(URLError(.timedOut)))
        let source = try SupabaseRealtimeSource(client: app.gateway.client, gate: app.gateway.gate, userId: app.userId, testAccount: TestAccountSetting(userId: app.userId))
        await #expect { _ = try await source.subscribe { _ in } } throws: { ($0 as? SyncFailure)?.urlError == .notConnectedToInternet }
        #expect(app.gateway.client.channels.isEmpty)
        #expect(app.lines.last == readAccount)
    }

    @Test func aVaultThatChangedOnAnotherDeviceLocksTheAppAtTheFirstPullAndThePullIsNotSent() async throws {
        let app = OfflineApp()
        await app.unlockOffline()
        app.recorder.server.changeRecords(afterSkippingReads: 0, userId: app.account.userId) { metadata in
            var vault = metadata["vault"]!.objectValue!
            vault["keyCheckVersion"] = .integer(2)
            metadata["vault"] = .object(vault)
        }
        let before = app.lines.count
        await #expect { _ = try await app.noteServer().noteIdsPage(afterId: nil, limit: 10) } throws: { ($0 as? SyncFailure)?.isCancellation == true }
        #expect(app.lines.dropFirst(before).elementsEqual([readAccount]))
        #expect(app.session.screen == .locked)
        #expect(app.session.unlockNoticeText == UnlockCopy.changedElsewhere)
        #expect(app.session.keyHolder.isEmpty)
        #expect(app.storage.load() == nil)
    }

    @Test func anUnlockWithAConnectionSendsWhatItAlwaysDid() async throws {
        let app = OfflineApp()
        await app.signInAndUnlock()
        _ = try await app.noteServer().readSchemaVersion()
        await app.session.signOut()
        #expect(app.lines == [
            "POST /auth/v1/token?grant_type=password", readAccount, readAccount,
            "GET /auth/v1/user", // the marker for older apps: is it there?
            "GET /rest/v1/schema_version?select=version", "POST /auth/v1/logout?scope=global",
        ])
        #expect(app.storage.load() == nil)
    }

    // MARK: An app that is updated

    /// What the last version of the app left on a phone: a copy of the key records and a key
    /// behind Face ID, both made from `user_metadata`. The text is written out here, so a
    /// change to what this build writes cannot change what the old one wrote.
    @Test(arguments: ["the same passphrase", "one changed on the web since"], ["the passphrase", "Face ID"])
    func theCopyAndTheFaceIDKeyFromBeforeTheTableStillOpen(since: String, with way: String) async throws {
        let app = OfflineApp()
        let records = try JSONEncoder().encode(JSONValue.object(app.account.metadata))
        let old = #"{"version":1,"userId":"\#(app.account.userId)","records":\#(String(decoding: records, as: UTF8.self))}"#
        let keychain = MemoryKeychain(), face = SuiteDefaults()
        func launch() async {
            await app.launch(BiometricUnlock(keychain: keychain, defaults: face.defaults))
            #expect(app.session.screen == .locked)
        }
        // Signed in and with Face ID on, as the old app was.
        await app.signInAndUnlock(BiometricUnlock(keychain: keychain, defaults: face.defaults))
        await app.session.setBiometricUnlock(true)
        #expect(keychain.item(app.account.userId)?.info.keyCheckVersion == 1)
        _ = app.storage.save(Data(old.utf8))

        // Offline, both open what they always did.
        app.recorder.server.fail(everyRequestWith: .notConnectedToInternet)
        await launch()
        if way == "Face ID" { await app.session.unlockWithBiometrics() } else { await app.unlock() }
        #expect(app.session.screen == .unlocked)

        // The first contact compares them with the row. `user_metadata` holds only the marker.
        app.recorder.server.fail(everyRequestWith: nil)
        let isChanged = since != "the same passphrase"
        if isChanged {
            app.recorder.server.changeRecords(userId: app.account.userId) { records in
                var vault = records["vault"]!.objectValue!
                vault["wrappedKey"] = .string(Data(count: 80).base64EncodedString())
                vault["wrapVersion"] = .integer(2)
                vault["keyCheckVersion"] = .integer(2)
                records["vault"] = .object(vault)
            }
        }
        _ = try? await app.noteServer().readSchemaVersion()
        #expect(app.session.screen == (isChanged ? .locked : .unlocked))
        #expect(app.session.unlockNoticeText == (isChanged ? UnlockCopy.changedElsewhere : nil))
        #expect((app.storage.load() == nil) == isChanged)
        #expect((keychain.item(app.account.userId) == nil) == isChanged)

        guard !isChanged else { return }
        // With a connection, Face ID opens from the row too.
        await launch()
        await app.session.unlockWithBiometrics()
        #expect(app.session.screen == .unlocked)
        #expect(app.session.unconfirmed == nil)
    }

    // MARK: What counts as no connection

    /// The refresh of the token is part of the read of the account.
    @Test(arguments: ["no answer", "a rate limit", "a server error", "refused"])
    func theTokenRefreshIsPartOfTheRead(refresh: String) async {
        let app = OfflineApp()
        app.recorder.server.tokenLifetime = 5
        await app.signInAndUnlock()
        app.session.lock()
        switch refresh {
        case "no answer": app.recorder.server.scriptRefreshes(.failure(URLError(.notConnectedToInternet)))
        case "a rate limit": app.recorder.server.scriptRefreshes(.json(status: 429, ["msg": .string("fake")]))
        case "a server error": app.recorder.server.scriptRefreshes(.json(status: 400, ["msg": .string("fake")]))
        default: app.recorder.server.scriptRefreshes(.json(status: 400, ["code": .string("refresh_token_not_found"), "msg": .string("fake")]))
        }
        await app.unlock()
        #expect(app.session.screen == ["no answer": .unlocked, "refused": .signIn][refresh, default: .locked])
        #expect((app.storage.load() == nil) == (refresh == "refused"))
    }

    @Test func aCancelledReadIsNeitherAnAnswerNorALostConnection() async {
        let app = OfflineApp()
        await app.signInAndUnlock()
        app.session.lock()
        app.recorder.server.scriptAccountReads(.failure(URLError(.cancelled)))
        await app.unlock()
        #expect(app.session.screen == .locked)
        #expect(app.session.unlockNoticeText != UnlockCopy.network)
        app.recorder.server.scriptAccountReads(.failure(URLError(.cancelled)))
        await #expect(throws: CancellationError.self) { _ = try await app.gateway.metadataReader.readAccount() }
    }

    @Test func onlyAFailureBeforeAnyStatusIsNoConnection() {
        for code in [URLError.Code.notConnectedToInternet, .timedOut, .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost, .networkConnectionLost, .secureConnectionFailed, .serverCertificateUntrusted] {
            #expect(SupabaseAuthGateway.isNetwork(URLError(code)), "\(code)")
        }
        for code in [URLError.Code.cancelled, .badServerResponse, .cannotParseResponse, .cannotDecodeContentData, .httpTooManyRedirects] {
            #expect(!SupabaseAuthGateway.isNetwork(URLError(code)), "\(code)")
        }
    }

    // MARK: The stored sign-in

    @Test func aStoredSignInThatCannotBeReadIsNotASignOut() async throws {
        let storage = InMemoryAuthStorage()
        let recorder = Recorder()
        let account = VectorAccounts.named("migrated")
        recorder.server.add(account)
        let first = recorder.gateway(storage: storage)
        _ = try await first.signIn(email: account.email, password: VectorAccounts.password)
        // The app is running: what it read last still counts.
        storage.readsFail = true
        #expect(try await first.restoreSession()?.id.value == account.userId)
        // A new launch has nothing to go by, and says so.
        let second = recorder.gateway(storage: storage)
        await #expect(throws: AuthGatewayError.storedSignInUnreadable) { _ = try await second.restoreSession() }
        storage.readsFail = false
        #expect(try await second.restoreSession()?.id.value == account.userId)
        await second.signOut()
        #expect(try await second.restoreSession() == nil)
    }
}

@Suite("The gate has no way around it")
struct GatedSessionSourceTests {
    /// `URLSession` is named only where it is made and gated, and by the read of the account.
    /// Nothing asks supabase-swift to send a table, storage or function request itself.
    @Test func noOtherFileSendsARequestItself() throws {
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/YidhanSupabase")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        #expect(files.count > 8)
        for file in files {
            let code = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
            if !["GatedSession.swift", "SupabaseAuthGateway.swift", "SessionFactory.swift"].contains(file.lastPathComponent) {
                #expect(!code.contains(#/\bURLSession\b/#), "\(file.lastPathComponent)")
            }
            for call in ["client.from(", "client.rpc(", "client.functions", "client.storage", "client.schema("] {
                #expect(!code.contains(call), "\(file.lastPathComponent) \(call)")
            }
            if code.contains("client.channel(") { #expect(code.contains("gate.pass()")) }
        }
    }
}
