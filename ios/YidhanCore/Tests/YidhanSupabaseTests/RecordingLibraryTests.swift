import Foundation
import Supabase
import Testing
@testable import YidhanCore
@testable import YidhanSupabase

// 166-2: the library pull through the real supabase-swift client, answered by the
// recorder. Every note, title and id here is fake.

/// Rows the fake server serves, sealed with a vector account's key.
enum PulledFixtures {
    static func noteId(_ index: Int) -> String {
        String(format: "c0000000-0000-4000-8000-%012d", index)
    }

    static func keys(_ account: VectorAccounts.Account) -> MasterKey {
        let hex = account.masterKeyHex!
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        return try! MasterKey(bytes: bytes)
    }

    static func noteRow(index: Int, account: VectorAccounts.Account, keys: MasterKey, deletedAt: String? = nil) -> JSONValue {
        let id = noteId(index)
        let userId = LowercaseUUID(account.userId)!
        let note = try! ValidatedNote(title: "Fake note \(index)", content: "<p>Fake body \(index)</p>")
        let sealed = try! NoteCipher.encrypt(note, noteId: LowercaseUUID(id)!, userId: userId, keys: keys)
        return .object([
            "id": .string(id),
            "user_id": .string(userId.value),
            "title": .string(""),
            "content": .string(""),
            "encrypted_payload": .string(sealed.ciphertext),
            "encryption_iv": .string(sealed.iv),
            "encryption_version": .integer(sealed.version),
            "content_hash": .string(sealed.contentHash),
            "pinned": .bool(index == 1),
            "deleted_at": deletedAt.map(JSONValue.string) ?? .null,
            "created_at": .string("2026-12-01T09:00:00.123456+00:00"),
            "updated_at": .string("2026-12-1\(index % 10)T09:00:00.123456+00:00"),
            "display_updated_at": .null,
        ])
    }

    /// `count` notes for the account, one tag on the first note.
    static func seed(_ server: FakeSupabaseServer, account: VectorAccounts.Account, count: Int, extra: [JSONValue] = []) {
        let keys = keys(account)
        let notes = (1...max(count, 1)).prefix(count).map { noteRow(index: $0, account: account, keys: keys) } + extra
        server.setRows(notes, table: "notes", userId: account.userId)
        server.setRows([.object(["id": .string("d0000000-0000-4000-8000-000000000001"), "user_id": .string(account.userId), "name": .string("Fake tag"), "color": .string("sage")])], table: "tags", userId: account.userId)
        if count > 0 {
            server.setRows([.object(["note_id": .string(noteId(1)), "tag_id": .string("d0000000-0000-4000-8000-000000000001")])], table: "note_tags", userId: account.userId)
        }
    }

    /// The three reads of one pull, as the recorder writes them, one page each.
    static func pull(pageSize: Int = 1000) -> [String] {
        [
            "GET /rest/v1/notes?limit=\(pageSize)&offset=0&order=id.asc.nullslast&select=*",
            "GET /rest/v1/tags?limit=\(pageSize)&offset=0&order=id.asc.nullslast&select=*",
            "GET /rest/v1/note_tags?limit=\(pageSize)&offset=0&order=note_id.asc.nullslast,tag_id.asc.nullslast&select=note_id,tag_id",
        ]
    }

    static let serverError = FakeSupabaseServer.Reply.json(status: 500, ["code": .string("XX000"), "message": .string("fake server error"), "details": .null, "hint": .null])
    static let refusedJWT = FakeSupabaseServer.Reply.json(status: 401, ["code": .string("PGRST301"), "message": .string("JWT expired"), "details": .null, "hint": .null])
}

@MainActor
@Suite("Recording client: the library pull")
struct RecordingLibraryTests {
    func unlocked(_ recorder: Recorder, _ account: VectorAccounts.Account, storage: InMemoryAuthStorage = InMemoryAuthStorage(), pageSize: Int = 1000) async -> AppSession {
        let session = AppSession(gateway: recorder.gateway(storage: storage, notePageSize: pageSize))
        await session.start()
        await session.signIn(email: account.email, password: VectorAccounts.password)
        await session.unlock(passphrase: account.rightPassphrase)
        #expect(session.screen == .unlocked)
        await session.followUpsFinished()
        return session
    }

    @Test func thePullReadsNotesTagsAndLinksAndDecrypts() async throws {
        let account = VectorAccounts.named("migrated")
        let recorder = Recorder()
        recorder.server.add(account)
        PulledFixtures.seed(recorder.server, account: account, count: 3)
        let session = await unlocked(recorder, account)
        let before = recorder.requests.count

        await session.loadLibrary()

        let notes = session.library.notes
        #expect(notes.count == 3)
        #expect(Set(notes.map(\.title)) == ["Fake note 1", "Fake note 2", "Fake note 3"])
        #expect(notes.first { $0.title == "Fake note 1" }?.tags.map(\.name) == ["Fake tag"])
        #expect(notes.first { $0.title == "Fake note 1" }?.pinned == true)
        #expect(recorder.requests.dropFirst(before).map(\.description) == PulledFixtures.pull())
        let pulls = recorder.requests.dropFirst(before)
        #expect(pulls.allSatisfy { $0.headers["Authorization"]?.hasPrefix("Bearer ") == true && $0.headers["apikey"] == "fake-anon-key" })
        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
    }

    @Test func aSecondPageIsFetchedAndTheLibraryIsWhole() async {
        let account = VectorAccounts.named("migrated")
        let recorder = Recorder()
        recorder.server.add(account)
        PulledFixtures.seed(recorder.server, account: account, count: 5)
        let session = await unlocked(recorder, account, pageSize: 2)
        let before = recorder.requests.count

        await session.loadLibrary()

        #expect(session.library.notes.count == 5)
        let noteReads = recorder.requests.dropFirst(before).filter { $0.path == "/rest/v1/notes" }.map { $0.query["offset"] }
        #expect(noteReads == ["0", "2", "4"])
        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
    }

    @Test func anExactlyFullLastPageReadsOneMoreEmptyPage() async {
        let account = VectorAccounts.named("migrated")
        let recorder = Recorder()
        recorder.server.add(account)
        PulledFixtures.seed(recorder.server, account: account, count: 4)
        let session = await unlocked(recorder, account, pageSize: 2)
        let before = recorder.requests.count

        await session.loadLibrary()

        #expect(session.library.notes.count == 4)
        #expect(recorder.requests.dropFirst(before).filter { $0.path == "/rest/v1/notes" }.map { $0.query["offset"] } == ["0", "2", "4"])
    }

    @Test func aFailedSecondPageShowsNoHalfLibrary() async {
        let account = VectorAccounts.named("migrated")
        let recorder = Recorder()
        recorder.server.add(account)
        PulledFixtures.seed(recorder.server, account: account, count: 5)
        recorder.server.scriptRest(table: "notes", offset: 2, PulledFixtures.serverError)
        let session = await unlocked(recorder, account, pageSize: 2)

        await session.loadLibrary()

        #expect(session.library.state == .failed(.server))
        #expect(session.library.notes.isEmpty)
        #expect(session.screen == .unlocked, "a server error is not a sign-out")
    }

    @Test func aSecondPageThatFailsOfflineShowsTheOfflineState() async {
        let account = VectorAccounts.named("migrated")
        let recorder = Recorder()
        recorder.server.add(account)
        PulledFixtures.seed(recorder.server, account: account, count: 5)
        recorder.server.scriptRest(table: "notes", offset: 2, .failure(URLError(.notConnectedToInternet)))
        let session = await unlocked(recorder, account, pageSize: 2)

        await session.loadLibrary()

        #expect(session.library.state == .failed(.offline))
    }

    @Test func aFailedTagsReadFailsThePullToo() async {
        let account = VectorAccounts.named("migrated")
        let recorder = Recorder()
        recorder.server.add(account)
        PulledFixtures.seed(recorder.server, account: account, count: 2)
        recorder.server.scriptRest(table: "note_tags", offset: 0, PulledFixtures.serverError)
        let session = await unlocked(recorder, account)

        await session.loadLibrary()

        #expect(session.library.state == .failed(.server))
    }

    @Test func aFailedRefreshKeepsTheLastWholeList() async {
        let account = VectorAccounts.named("migrated")
        let recorder = Recorder()
        recorder.server.add(account)
        PulledFixtures.seed(recorder.server, account: account, count: 5)
        let session = await unlocked(recorder, account, pageSize: 2)
        await session.loadLibrary()
        #expect(session.library.notes.count == 5)

        recorder.server.scriptRest(table: "notes", offset: 4, PulledFixtures.serverError)
        await session.loadLibrary()

        #expect(session.library.state == .loaded(notes: session.library.notes, refreshFailure: .server))
        #expect(session.library.notes.count == 5)
    }

    @Test func aPlaintextRowFromTheServerFailsClosed() async {
        let account = VectorAccounts.named("migrated")
        let recorder = Recorder()
        recorder.server.add(account)
        let plaintext: JSONValue = .object([
            "id": .string(PulledFixtures.noteId(9)),
            "user_id": .string(account.userId),
            "title": .string("Plaintext title"),
            "content": .string("<p>Plaintext</p>"),
            "encrypted_payload": .null,
            "encryption_iv": .null,
            "encryption_version": .null,
            "content_hash": .null,
            "pinned": .bool(false),
            "deleted_at": .null,
            "created_at": .string("2026-12-01T09:00:00+00:00"),
            "updated_at": .string("2026-12-01T09:00:00+00:00"),
        ])
        PulledFixtures.seed(recorder.server, account: account, count: 2, extra: [plaintext])
        let session = await unlocked(recorder, account)

        await session.loadLibrary()

        #expect(session.library.state == .failed(.unsafeData))
        #expect(session.library.notes.isEmpty)
    }

    @Test func anEmptyAccountShowsTheEmptyState() async {
        let account = VectorAccounts.named("migrated")
        let recorder = Recorder()
        recorder.server.add(account)
        let session = await unlocked(recorder, account)
        await session.loadLibrary()
        #expect(session.library.state == .loaded(notes: [], refreshFailure: nil))
    }

    @Test func aTrashedNoteIsLeftOutAndNothingIsCleanedUp() async {
        let account = VectorAccounts.named("migrated")
        let recorder = Recorder()
        recorder.server.add(account)
        let trashed = PulledFixtures.noteRow(index: 7, account: account, keys: PulledFixtures.keys(account), deletedAt: "2020-01-01T00:00:00+00:00")
        PulledFixtures.seed(recorder.server, account: account, count: 2, extra: [trashed])
        let session = await unlocked(recorder, account)

        await session.loadLibrary()

        #expect(session.library.notes.count == 2)
        #expect(!session.library.notes.contains { $0.title == "Fake note 7" })
        #expect(recorder.violations.isEmpty, "an expired note is not deleted: \(recorder.violations)")
    }

    @Test func aTokenRefusedMidPullRefreshesOnceAndKeepsTheSession() async {
        let account = VectorAccounts.named("migrated")
        let recorder = Recorder()
        recorder.server.add(account)
        PulledFixtures.seed(recorder.server, account: account, count: 2)
        let storage = InMemoryAuthStorage()
        let session = await unlocked(recorder, account, storage: storage)
        recorder.server.scriptRest(table: "tags", offset: 0, PulledFixtures.refusedJWT)
        let before = recorder.requests.count

        await session.loadLibrary()

        #expect(session.library.notes.count == 2)
        let pull = PulledFixtures.pull()
        #expect(recorder.requests.dropFirst(before).map(\.description) == [
            pull[0], pull[1], "POST /auth/v1/token?grant_type=refresh_token", pull[1], pull[2],
        ])
        #expect(!storage.isEmpty)
        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
    }

    @Test func aRevokedSessionMidPullSignsOutAndShowsNothing() async {
        let account = VectorAccounts.named("migrated")
        let recorder = Recorder()
        recorder.server.add(account)
        PulledFixtures.seed(recorder.server, account: account, count: 2)
        let storage = InMemoryAuthStorage()
        let session = await unlocked(recorder, account, storage: storage)
        recorder.server.revokeAll(userId: account.userId)

        await session.loadLibrary()

        #expect(session.screen == .signIn)
        #expect(session.library.state == .idle)
        #expect(session.keyHolder.isEmpty)
        #expect(storage.isEmpty)
        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
    }

    @Test func aPullThatReturnsAfterSignOutAndASignInAsAnotherUserIsDroppedAndLeavesTheirSessionAlone() async throws {
        let first = VectorAccounts.named("migrated")
        let second = VectorAccounts.named("migrated-other-user")
        let recorder = Recorder()
        recorder.server.add(first)
        recorder.server.add(second)
        PulledFixtures.seed(recorder.server, account: first, count: 2)
        let storage = InMemoryAuthStorage()
        let session = await unlocked(recorder, first, storage: storage)

        let held = HeldReply()
        recorder.server.holdRestRead(table: "notes", offset: 0, held)
        let loading = Task { await session.loadLibrary() }
        await held.untilArrived()
        await session.signOut()
        await session.signIn(email: second.email, password: VectorAccounts.password)
        #expect(session.screen == .locked)
        let secondSession = storage.snapshot
        let before = recorder.requests.count

        // The first user's read is answered now: 401, their tokens are gone.
        held.open()
        await loading.value

        #expect(session.library.state == .idle)
        #expect(session.library.notes.isEmpty)
        #expect(session.screen == .locked)
        #expect(storage.snapshot == secondSession, "the second user's session is untouched")
        let after = recorder.requests.dropFirst(before).map(\.description)
        #expect(!after.contains { $0.contains("refresh_token") || $0.contains("/auth/v1/logout") }, "\(after)")
        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
    }

    @Test func thePullAsksForTheOpenVaultsUserOnly() async throws {
        // The puller refuses a stored session that belongs to someone else.
        let first = VectorAccounts.named("migrated")
        let second = VectorAccounts.named("migrated-other-user")
        let recorder = Recorder()
        recorder.server.add(first)
        recorder.server.add(second)
        let gateway = recorder.gateway()
        _ = try await gateway.signIn(email: second.email, password: VectorAccounts.password)
        let puller = try #require(gateway.notePuller)

        await #expect(throws: VaultProcedureError.accountChanged) {
            _ = try await puller.pull(for: LowercaseUUID(first.userId)!)
        }
        #expect(!recorder.requests.contains { $0.path.hasPrefix("/rest/v1/") })
    }
}
