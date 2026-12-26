import Foundation
import Supabase
import Testing
@testable import YidhanCore
@testable import YidhanSupabase

// 173-2: the account export's server read, through the real gateway and the recording
// client. The recorder refuses every write. Every name, email, tag and token is fake.

@MainActor
@Suite("Recording client: the account export read", .serialized)
struct AccountExportRecordingTests {
    static let otherUser = "c0000000-0000-4000-8000-0000000000ff"

    func signedIn(_ recorder: Recorder, fullName: JSONValue? = .string("Fake Name")) async -> (AppSession, VectorAccounts.Account) {
        let account = VectorAccounts.named("migrated")
        var metadata = account.metadata
        if let fullName { metadata["full_name"] = fullName }
        recorder.server.add(FakeSupabaseServer.Account(email: account.email, password: VectorAccounts.password, userId: account.userId, metadata: metadata))
        let session = AppSession(gateway: recorder.gateway())
        await session.start()
        await session.signIn(email: account.email, password: VectorAccounts.password)
        return (session, account)
    }

    static func tag(_ id: String, _ name: String, userId: String) -> JSONValue {
        .object(["id": .string(id), "name": .string(name), "color": .string("sage"), "user_id": .string(userId)])
    }

    static func share(_ noteId: String, token: String, expiresAt: JSONValue, userId: String) -> JSONValue {
        .object([
            "share_token": .string(token), "expires_at": expiresAt, "created_at": .string("2026-12-01T00:00:00.5+00:00"),
            "note_id": .string(noteId), "user_id": .string(userId), "notes": .object(["id": .string(noteId)]),
        ])
    }

    @Test func itReadsTheProfileTagsAndShareLinksWithGetsOnly() async throws {
        let recorder = Recorder()
        let (session, account) = await signedIn(recorder)
        recorder.server.setRows([Self.tag("d0000000-0000-4000-8000-000000000001", "Fake tag", userId: account.userId)], table: "tags", userId: account.userId)
        recorder.server.setRows([
            Self.share("c0000000-0000-4000-8000-000000000001", token: "ZmFrZS10b2tlbg", expiresAt: .null, userId: account.userId),
        ], table: "note_shares", userId: account.userId)
        let reader = try #require(session.accountExportReader)
        let before = recorder.requests.count

        let details = try await reader.details(for: LowercaseUUID(account.userId)!)

        #expect(details.profile == AccountProfile(displayName: "Fake Name", email: account.email))
        #expect(details.tags == [LibraryTag(id: "d0000000-0000-4000-8000-000000000001", name: "Fake tag", color: "sage")])
        #expect(details.shareLinks == [AccountShareLink(noteId: "c0000000-0000-4000-8000-000000000001", token: "ZmFrZS10b2tlbg", expiresAt: nil, createdAt: "2026-12-01T00:00:00.5+00:00")])
        let sent = recorder.requests.dropFirst(before)
        #expect(sent.map(\.method) == ["GET", "GET"])
        #expect(sent.map(\.path) == ["/rest/v1/tags", "/rest/v1/note_shares"])
        let shares = try #require(sent.last)
        #expect(shares.query["user_id"] == "eq.\(account.userId)")
        #expect(shares.query["revoked_at"] == "is.null")
        #expect(shares.query["order"] == "created_at.desc,id.asc")
        #expect(shares.query["select"] == "share_token,expires_at,created_at,note_id,user_id,notes!inner(id)")
        #expect(sent.first?.query["user_id"] == "eq.\(account.userId)")
        #expect(sent.allSatisfy { $0.headers["Authorization"]?.hasPrefix("Bearer ") == true })
        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
    }

    /// The web writes `full_name || null`: an empty name, or none, is null.
    @Test(arguments: [JSONValue?.none, .some(.string("")), .some(.integer(5))])
    func noUsableNameIsNull(_ fullName: JSONValue?) async throws {
        let recorder = Recorder()
        let (session, account) = await signedIn(recorder, fullName: fullName)
        let details = try await #require(session.accountExportReader).details(for: LowercaseUUID(account.userId)!)
        #expect(details.profile.displayName == nil)
    }

    @Test func aRowForAnotherUserFailsTheRead() async throws {
        let recorder = Recorder()
        let (session, account) = await signedIn(recorder)
        recorder.server.setRows([
            Self.share("c0000000-0000-4000-8000-000000000001", token: "dGhlaXJz", expiresAt: .null, userId: Self.otherUser),
        ], table: "note_shares", userId: account.userId)
        await #expect(throws: AccountExportFailure.server) {
            try await #require(session.accountExportReader).details(for: LowercaseUUID(account.userId)!)
        }
    }

    @Test func aDifferentUserIdSendsNothing() async throws {
        let recorder = Recorder()
        let (session, _) = await signedIn(recorder)
        let before = recorder.requests.count
        await #expect(throws: AccountExportFailure.accountChanged) {
            try await #require(session.accountExportReader).details(for: LowercaseUUID(Self.otherUser)!)
        }
        #expect(recorder.requests.dropFirst(before).filter { $0.path.hasPrefix("/rest/") }.isEmpty)
    }

    @Test func aServerErrorFailsTheRead() async throws {
        let recorder = Recorder()
        let (session, account) = await signedIn(recorder)
        recorder.server.scriptRest(table: "note_shares", offset: 0, PulledFixtures.serverError)
        await #expect(throws: AccountExportFailure.server) {
            try await #require(session.accountExportReader).details(for: LowercaseUUID(account.userId)!)
        }
    }

    @Test func noConnectionIsOffline() async throws {
        let recorder = Recorder()
        let (session, account) = await signedIn(recorder)
        recorder.server.scriptRest(table: "tags", offset: 0, .failure(URLError(.notConnectedToInternet)))
        await #expect(throws: AccountExportFailure.offline) {
            try await #require(session.accountExportReader).details(for: LowercaseUUID(account.userId)!)
        }
    }

    @Test func aFullPageReadsTheNextOne() async throws {
        let recorder = Recorder()
        let account = VectorAccounts.named("migrated")
        recorder.server.add(account)
        let gateway = recorder.gateway()
        let session = AppSession(gateway: gateway)
        await session.start()
        await session.signIn(email: account.email, password: VectorAccounts.password)
        let rows = (1...3).map { Self.tag(String(format: "d0000000-0000-4000-8000-%012d", $0), "Tag \($0)", userId: account.userId) }
        recorder.server.setRows(rows, table: "tags", userId: account.userId)
        let reader = SupabaseAccountExportReader(
            client: gateway.client, restURL: recorder.configuration.url.appending(path: "rest/v1"),
            anonKey: "fake-anon-key", urlSession: GatedSession(recorder.urlSession(), gate: RequestGate()), pageSize: 2
        )
        let before = recorder.requests.count
        let details = try await reader.details(for: LowercaseUUID(account.userId)!)
        #expect(details.tags.count == 3)
        #expect(recorder.requests.dropFirst(before).filter { $0.path == "/rest/v1/tags" }.map { $0.query["offset"] } == ["0", "2"])
    }
}
