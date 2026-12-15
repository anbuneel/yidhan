import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// Where the sync writes must not fire (168-2): no permission, another account, a lock
// mid-send, a refused session, malformed or unsupported rows, error codes that must not
// be read as something else.

@Suite("Sync writes: should not fire")
struct SyncWritesShouldNotFireTests {
    // MARK: Permission

    // The editing switch is on. These two read it as off (`withSwitchOff`), so a flip
    // back finds the server's and the transport's own guards tested. The switch-on cases
    // are in `RealAccountEditingTests`.

    @Test func switchOffNoTransportIsBuiltForANonTestAccountOrWithNoTestAccount() async throws {
        let h = try WriteHarness()
        try await h.signIn(other: true)

        #expect(throws: SupabaseNoteWriteServer.BuildError.editingNotAllowed) { try h.server(user: Kit.otherUser, testAccount: Kit.testAccount.withSwitchOff) }
        #expect(throws: SupabaseNoteWriteServer.BuildError.editingNotAllowed) { try h.server(user: Kit.testUser, testAccount: TestAccountSetting.none.withSwitchOff) }
        #expect(throws: SupabaseNoteWriteServer.BuildError.editingNotAllowed) { try h.server(user: Kit.otherUser, testAccount: TestAccountSetting.none.withSwitchOff) }
        // The transport refuses a store whose user may not edit, and a server for
        // another user.
        let unchecked = SupabaseNoteWriteServer(unchecked: h.gateway.client, configuration: h.fake.configuration, urlSession: h.urlSession, userId: Kit.otherUser, testAccount: TestAccountSetting.none.withSwitchOff)
        #expect(throws: LocalNoteDatabase.Failure.editingNotAllowed) { try ServerSyncTransport(store: h.store, server: unchecked, testAccount: TestAccountSetting.none.withSwitchOff) }
        #expect(throws: LocalNoteDatabase.Failure.transportForAnotherUser) { try ServerSyncTransport(store: h.store, server: unchecked, testAccount: Kit.testAccount) }
        // And the store itself does not open for them.
        #expect(throws: LocalNoteDatabase.Failure.editingNotAllowed) { try Kit.open(h.directory, user: Kit.otherUser, setting: Kit.testAccount.withSwitchOff) }
        #expect(throws: LocalNoteDatabase.Failure.editingNotAllowed) { try Kit.open(h.directory, setting: TestAccountSetting.none.withSwitchOff) }

        #expect(h.fake.restRequests.isEmpty)
    }

    /// Every request checks `EditingPermission` again, so a server built around the
    /// check still sends nothing.
    @Test func switchOffEverySendChecksEditingPermission() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        for account in [TestAccountSetting.none.withSwitchOff, TestAccountSetting(userId: Kit.otherUser).withSwitchOff] {
            let server = SupabaseNoteWriteServer(unchecked: h.gateway.client, configuration: h.fake.configuration, urlSession: h.urlSession, userId: Kit.testUser, testAccount: account)
            await #expect(throws: SyncFailure.writesNotAllowed) { try await server.noteStamp(id: noteId) }
            await #expect(throws: SyncFailure.writesNotAllowed) { try await server.insertNote(WriteBody(["id": .string(noteId)])) }
            await #expect(throws: SyncFailure.writesNotAllowed) { try await server.deleteNote(id: noteId) }
        }
        #expect(h.fake.restRequests.isEmpty)
    }

    // MARK: Accounts and sessions

    /// A stored session for another user is refused before any request. The entry is
    /// left as it was.
    @Test func anotherUsersSessionIsRefusedBeforeAnyRequest() async throws {
        let h = try await WriteHarness.make()
        _ = try h.createNote()
        let transport = try h.transport()
        try await h.signIn(other: true)
        h.fake.clearLog()

        let drain = SyncDrain(store: h.store, transport: transport, policy: .immediate, now: { Kit.now })
        let result = try await drain.drain()

        #expect(result.untouched == 1)
        #expect(h.fake.restRequests.isEmpty)
        let entry = try #require(try h.store.queueEntries().first)
        #expect(entry.retryCount == 0)
        #expect(entry.lastError == nil)
    }

    /// A sign-in as another user between two sends: the second is refused, and nothing
    /// of the first user's goes out under the second user's token.
    @Test func aSignInAsAnotherUserBetweenTwoSendsRefusesTheSecond() async throws {
        let h = try await WriteHarness.make()
        let first = try h.createNote(), second = try h.createNote()
        let transport = try h.transport()
        let entries = try h.store.pendingQueue()
        let firstEntry = try #require(entries.first { $0.entityId == first })
        let secondEntry = try #require(entries.first { $0.entityId == second })

        #expect(await transport.send(firstEntry) == .processed)
        let sentBefore = h.fake.restRequests.count
        try await h.signIn(other: true)
        let otherToken = try #require(h.accessToken)

        let outcome = await transport.send(secondEntry)

        #expect(outcome == .failed(.accountChanged))
        #expect(h.fake.restRequests.count == sentBefore)
        #expect(!h.fake.restRequests.contains { $0.token == otherToken })
        #expect(h.fake.note(second) == nil)
    }

    /// The 166-1 rule: a 401 gets one refresh and one retry.
    @Test func a401GetsOneRefreshAndOneRetry() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        let oldToken = try #require(h.accessToken)
        h.fake.expire(token: oldToken)
        h.fake.clearLog()

        let result = try await h.runDrain()

        #expect(result.processed == 1)
        let paths = h.fake.requests.map { "\($0.method) \($0.path)" }
        #expect(paths == [
            "GET /rest/v1/notes",
            "POST /auth/v1/token",
            "GET /rest/v1/notes",
            "POST /rest/v1/notes",
        ])
        #expect(h.fake.restRequests[0].token == oldToken)
        #expect(h.fake.restRequests[1].token != oldToken)
        #expect(h.fake.note(noteId) != nil)
    }

    /// A second refusal ends the session. Nothing is recorded against the entry, and
    /// nothing more is sent.
    @Test func aSecondRefusalEndsTheSessionAndRecordsNothing() async throws {
        let h = try await WriteHarness.make()
        _ = try h.createNote()
        _ = try h.createNote()
        h.fake.script(.pgError(401, code: "PGRST301", message: "JWT expired")) { $0.isRest }
        h.fake.script(.pgError(401, code: "PGRST301", message: "JWT expired")) { $0.isRest }
        h.fake.clearLog()
        let drain = SyncDrain(store: h.store, transport: try h.transport(), policy: .immediate, concurrencyLimit: 1, now: { Kit.now })

        let result = try await drain.drain()

        #expect(result.untouched == 2)
        #expect(h.fake.restRequests.count == 2)
        #expect(h.accessToken == nil)
        #expect(try h.store.queueEntries().allSatisfy { $0.retryCount == 0 && $0.lastError == nil })
    }

    /// A 403 with `42501` is row-level security: the row's answer, not the session's.
    /// No refresh; the entry blocks with its code.
    @Test func aRowLevelSecurityRefusalIsNotASessionProblem() async throws {
        let h = try await WriteHarness.make()
        _ = try h.createNote()
        h.fake.script(.pgError(403, code: "42501", message: "new row violates row-level security policy")) { $0.method == "POST" && $0.isRest }
        h.fake.clearLog()

        let result = try await h.runDrain()

        #expect(result.blocked == 1)
        #expect(!h.fake.requests.contains { $0.path == "/auth/v1/token" })
        #expect(h.accessToken != nil)
        #expect(try h.store.queueEntries().first?.lastError?.hasPrefix("[42501]") == true)
    }

    /// A signed-out device sends nothing and records nothing.
    @Test func aSignedOutDeviceSendsNothing() async throws {
        let h = try await WriteHarness.make()
        _ = try h.createNote()
        let drain = try h.drain()
        await h.gateway.signOut()
        h.fake.clearLog()

        let result = try await drain.drain()

        #expect(result.untouched == 1)
        #expect(h.fake.requests.isEmpty)
    }

    // MARK: Lock during a send

    /// A lock (or auto-lock, or sign-out: all three end in `VaultKeyHolder.clear()`)
    /// while a create is in flight. The server took the write but the answer never
    /// arrived. Nothing is half-marked, and the next drain finds the row and inserts
    /// nothing.
    @Test @MainActor func aLockDuringASendHalfMarksNothing() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        let held = h.fake.hold { $0.method == "POST" && $0.isRest }
        let holder = VaultKeyHolder()
        holder.hold(Kit.key(), for: Kit.testUser)
        let drain = try h.drain()
        let observation = drain.stopOnKeyClear(holder)

        let running = Task { try await drain.drain() }
        await held.untilArrived()
        holder.clear()
        let result = try await running.value
        held.open()
        observation.cancel()

        #expect(result.stopped)
        #expect(result.processed == 0)
        let entry = try #require(try h.store.queueEntries().first)
        #expect(entry.retryCount == 0)
        #expect(entry.lastError == nil)
        let local = try h.local(noteId)
        #expect(local.syncStatus == "pending")
        #expect(local.serverUpdatedAtRaw == nil)
        #expect(local.lastSyncedAt == nil)
        #expect(h.fake.notes.count == 1)

        h.fake.clearLog()
        let next = try await h.runDrain()
        #expect(next.processed == 1)
        #expect(h.fake.restRequests.map(\.method) == ["GET"])
        #expect(h.fake.notes.count == 1)
        #expect(try h.local(noteId).syncStatus == "synced")
    }

    /// The same for an update: the next drain sees its own words on the server, raises
    /// no conflict, and writes once more over the version it read.
    @Test @MainActor func aLockDuringAnUpdateLeavesTheNextDrainCorrect() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.runDrain()
        try h.edit(noteId, html: "<p>Fake edit</p>")
        let held = h.fake.hold { $0.method == "PATCH" }
        let holder = VaultKeyHolder()
        holder.hold(Kit.key(), for: Kit.testUser)
        let drain = try h.drain()
        let observation = drain.stopOnKeyClear(holder)

        let running = Task { try await drain.drain() }
        await held.untilArrived()
        holder.clear()
        let result = try await running.value
        held.open()
        observation.cancel()

        #expect(result.stopped)
        #expect(try h.local(noteId).syncStatus == "pending")

        let next = try await h.runDrain()
        #expect(next.processed == 1)
        #expect(next.conflicts == 0)
        #expect(try h.local(noteId).syncStatus == "synced")
        #expect(try h.local(noteId).serverUpdatedAtRaw == h.fake.note(noteId)?.updatedAt)
    }

    // MARK: Malformed and unsupported rows

    /// None of these is ever sent. Each blocks, so it stays visible.
    @Test func anUnsupportedOrMalformedStoredRowIsNeverSent() async throws {
        let h = try await WriteHarness.make()
        let noteId = LowercaseUUID(UUID()).value
        let tagId = LowercaseUUID(UUID()).value
        let otherNote = LowercaseUUID(UUID()).value
        try h.writeDirectly { db in
            // A queued create in a format this build does not write.
            try LocalNoteDatabase.insertQueueEntry(db, operation: "create", entityType: "note", entityId: noteId, payload: #"{"content":"","content_hash":"aGFzaA==","encrypted_payload":"Y2lwaGVy","encryption_iv":"aXY=","encryption_version":2,"title":""}"#, at: 1)
            // A version that is a boolean, not a number.
            try LocalNoteDatabase.insertQueueEntry(db, operation: "create", entityType: "note", entityId: LowercaseUUID(UUID()).value, payload: #"{"content":"","content_hash":"aGFzaA==","encrypted_payload":"Y2lwaGVy","encryption_iv":"aXY=","encryption_version":true,"title":""}"#, at: 2)
            // An uppercase id.
            try LocalNoteDatabase.insertQueueEntry(db, operation: "delete", entityType: "note", entityId: noteId.uppercased(), payload: "{}", at: 3)
        }
        try h.store.enqueue(.create, entityType: .tag, entityId: tagId, payload: #"{"name":"Fake","color":"red"}"#, at: h.clock)
        try h.store.enqueue(.create, entityType: .tag, entityId: LowercaseUUID(UUID()).value, payload: #"{"name":"A name far longer than twenty","color":"gold"}"#, at: h.clock)
        try h.store.enqueue(.addTag, entityType: .noteTag, entityId: "\(noteId):\(tagId)", payload: #"{"noteId":"\#(otherNote)","tagId":"\#(tagId)"}"#, at: h.clock)
        try h.store.enqueue(.softDelete, entityType: .note, entityId: otherNote, payload: #"{"deletedAt":"yesterday"}"#, at: h.clock)
        try h.store.enqueue(.pin, entityType: .note, entityId: LowercaseUUID(UUID()).value, payload: #"{"pinned":1}"#, at: h.clock)

        let result = try await h.runDrain()

        #expect(result.blocked == 8)
        #expect(h.fake.restRequests.isEmpty)
    }

    /// A local row in a format this build does not write is never sent as an update.
    @Test func aLocalRowInAnUnsupportedFormatIsNeverSent() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.runDrain()
        try h.edit(noteId, html: "<p>Fake edit</p>")
        try h.writeDirectly { try $0.execute(sql: "UPDATE notes SET encryptionVersion = 2") }
        h.fake.clearLog()

        let result = try await h.runDrain()

        #expect(result.blocked == 1)
        #expect(h.fake.restRequests.isEmpty)
    }

    // MARK: Bodies

    /// Every body of every flow: no `user_id`, no `updated_at`, empty `title` and
    /// `content`, and only known columns. The fake records any breach as a violation;
    /// this runs a mix of flows and checks there is none, and that the ciphertext went
    /// out as it is stored.
    @Test func noBodyCarriesAColumnItShouldNot() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote(title: "Fake private title", html: "<p>Fake private words</p>")
        let tag = LowercaseUUID(UUID())
        try h.store.createTag(id: tag, name: "Fake", color: "gold", at: h.clock)
        try h.store.addTagToNote(noteId: LowercaseUUID(noteId)!, tagId: tag, at: h.clock)
        try await h.runDrain()
        try h.edit(noteId, title: "Fake private title", html: "<p>Fake private edit</p>")
        try SyncKit.pin(h.store, noteId: noteId, at: h.clock)
        try await h.runDrain()
        h.fake.otherDeviceDeletes(noteId)
        try h.edit(noteId, title: "Fake private title", html: "<p>Fake private rebuild</p>")
        try await h.runDrain()

        #expect(h.fake.violations.isEmpty)
        let local = try h.local(noteId)
        for request in h.fake.restRequests where !request.body.isEmpty {
            let text = String(decoding: request.body, as: UTF8.self)
            #expect(!text.contains("Fake private"))
            #expect(!text.contains("user_id"))
            #expect(request.bodyObject?["updated_at"] == nil, "\(request.line([:]))")
            if request.table == "notes", let body = request.bodyObject, body["encrypted_payload"] != nil {
                #expect(body["title"] as? String == "")
                #expect(body["content"] as? String == "")
            }
        }
        #expect(h.fake.note(noteId)?.encryptedPayload == local.encryptedPayload)
    }

    // MARK: Error codes

    /// queue: "keeps the Postgres error code in lastError so a block can be diagnosed",
    /// "should block non-retryable failures instead of dropping them" and "does not
    /// retry a server error merely because its message says network".
    @Test func errorsAreClassifiedByCodeAndStatusOnly() async throws {
        let cases: [(FakeWriteServer.Reply, expectBlocked: Bool, prefix: String?)] = [
            (.pgError(400, code: "23514", message: "check violation"), true, "[23514]"),
            (.pgError(400, code: "22P02", message: "network error while parsing"), true, "[22P02]"),
            (.pgError(503, code: "PGRST000", message: "could not connect"), false, "[PGRST000]"),
            (.pgError(409, code: "40001", message: "serialization failure"), false, "[40001]"),
            (.failure(URLError(.notConnectedToInternet)), false, nil),
            (.failure(URLError(.badURL)), true, nil),
        ]
        for (reply, expectBlocked, prefix) in cases {
            let h = try await WriteHarness.make()
            let noteId = try h.createNote()
            h.fake.script(reply) { $0.method == "POST" && $0.isRest }

            let result = try await h.runDrain()

            // Nothing is marked synced without a server-confirmed row.
            #expect(try h.local(noteId).syncStatus == "pending", "\(reply)")
            #expect(try h.local(noteId).serverUpdatedAtRaw == nil, "\(reply)")

            #expect(result.blocked == (expectBlocked ? 1 : 0), "\(reply)")
            #expect(result.failed == (expectBlocked ? 0 : 1), "\(reply)")
            if let prefix {
                #expect(try h.store.queueEntries().first?.lastError?.hasPrefix(prefix) == true, "\(reply)")
            }
        }
    }
}

@Suite("Server timestamps")
struct ServerTimestampTests {
    @Test func parsesPostgresAndISOForms() {
        let base = ServerTimestamp.milliseconds("2026-12-14T03:00:01.000Z")
        #expect(base == 1_797_217_201_000)
        #expect(ServerTimestamp.milliseconds("2026-12-14T03:00:01.123456+00:00") == 1_797_217_201_123)
        #expect(ServerTimestamp.milliseconds("2026-12-14 03:00:01.1+00") == 1_797_217_201_100)
        #expect(ServerTimestamp.milliseconds("2026-12-14T08:30:01.999999+05:30") == 1_797_217_201_999)
        #expect(ServerTimestamp.milliseconds("2026-12-13T23:00:01-0400") == 1_797_217_201_000)
        #expect(ServerTimestamp.milliseconds("2026-12-14T03:00Z") == 1_797_217_200_000)
        for bad in ["", "2026-12-14", "2026-12-14T03:00:01", "2026-12-14T03:00:01.Z", "2026-13-14T03:00:01Z", "2026-12-14T03:00:01Z junk", "yesterday"] {
            #expect(ServerTimestamp.milliseconds(bad) == nil, "\(bad)")
        }
    }

    @Test func isoStringMatchesToISOString() {
        #expect(ServerTimestamp.isoString(milliseconds: 1_797_217_201_123) == "2026-12-14T03:00:01.123Z")
        #expect(ServerTimestamp.isoString(milliseconds: 0) == "1970-01-01T00:00:00.000Z")
        #expect(ServerTimestamp.isoString(milliseconds: 951_782_400_000) == "2000-02-29T00:00:00.000Z")
        for ms: Int64 in [0, 1, 999, 1_797_217_201_123, 4_102_444_799_999] {
            #expect(ServerTimestamp.milliseconds(ServerTimestamp.isoString(milliseconds: ms)) == ms)
        }
    }

    @Test func aStampKeepsTheRawStringExactly() throws {
        let raw = "2026-12-14T08:30:01.123456+05:30"
        let stamp = try #require(ServerStamp(raw))
        #expect(stamp.raw == raw)
        #expect(SupabaseNoteWriteServer.formEncode(raw) == "2026-12-14T08%3A30%3A01.123456%2B05%3A30")
        #expect(SupabaseNoteWriteServer.formEncode("id, updated_at") == "id%2C+updated_at")
        #expect(SupabaseNoteWriteServer.cleanColumns("id, updated_at, content_hash") == "id,updated_at,content_hash")
    }
}

@Suite("Store migration 2")
struct StoreMigrationTwoTests {
    @Test func aVersionOneFileUpgradesAndKeepsItsRows() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let userDirectory = directory.appendingPathComponent(Kit.testUser.value, isDirectory: true)
        try FileManager.default.createDirectory(at: userDirectory, withIntermediateDirectories: true)
        let url = userDirectory.appendingPathComponent("notes.sqlite")
        do {
            let queue = try DatabaseQueue(path: url.path)
            try StoreSchema.migrator.migrate(queue, upTo: "1-notes-and-sync-queue")
            try queue.write { db in
                try db.execute(sql: """
                    INSERT INTO notes (id, userId, createdAt, updatedAt, syncStatus, localUpdatedAt, encryptedPayload, encryptionIv, encryptionVersion, contentHash)
                    VALUES (?, ?, 1, 1, 'pending', 1, 'Y2lwaGVy', 'aXY=', 1, 'aGFzaA==')
                    """, arguments: ["0a0b0c0d-1111-4222-8333-000000000001", Kit.testUser.value])
            }
        }

        let store = try Kit.open(directory)

        let row = try #require(try store.note(id: LowercaseUUID("0a0b0c0d-1111-4222-8333-000000000001")!))
        #expect(row.serverUpdatedAtRaw == nil)
        #expect(row.encryptedPayload == "Y2lwaGVy")
        let tables = try store.queue.read { try String.fetchAll($0, sql: "SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name") }
        #expect(tables.contains("tags"))
        #expect(tables.contains("noteTags"))
        #expect(tables.contains("noteConflicts"))
        // Migration 1 is as it shipped: its identifier is unchanged.
        let applied = try store.queue.read { try StoreSchema.migrator.appliedIdentifiers($0) }
        #expect(applied == ["1-notes-and-sync-queue", "2-server-writes", "3-pull-cursors", "4-realtime-conflicts"])
    }

    @Test func aTagColourMustBeAKnownKey() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        #expect(throws: LocalNoteDatabase.Failure.invalidEntry) { try store.createTag(id: LowercaseUUID(UUID()), name: "Fake", color: "red", at: Kit.now) }
        #expect(throws: (any Error).self) {
            try store.queue.write { db in
                try db.execute(sql: "INSERT INTO tags (id, userId, name, color, createdAt, syncStatus, localUpdatedAt) VALUES (?, ?, 'Fake', 'red', 1, 'pending', 1)", arguments: [LowercaseUUID(UUID()).value, Kit.testUser.value])
            }
        }
    }
}
