import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// Cases found by the reviews of PR 345 (168-2). Each failed before its fix.

@Suite("Sync writes: review cases")
struct SyncWritesReviewTests {
    private static func isCreateInsert(_ request: WriteRequest) -> Bool {
        request.method == "POST" && request.path == "/rest/v1/notes"
    }

    // MARK: A retried create that finds its row

    /// Create H1 landed and its reply was lost. Another device edits to H2, and this
    /// device edits to H3. The retried create must not take H2 as seen: a conflict, and
    /// the other device's words stay on the server.
    @Test @MainActor func aRetriedCreateNeverAdoptsAnotherDevicesEdit() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.landWithReplyLost(Self.isCreateInsert)
        #expect(h.fake.note(noteId) != nil)
        h.fake.otherDeviceEdits(noteId)
        try h.edit(noteId, html: "<p>Fake edit on this device</p>")

        let result = try await h.runDrain(concurrency: 1)
        _ = try await h.runDrain(concurrency: 1)

        // The create, and the update queued after it, each stop at the conflict.
        #expect(result.conflicts >= 1)
        #expect(result.processed == 0)
        #expect(h.fake.note(noteId)?.contentHash == "other-device-hash")
        let local = try h.local(noteId)
        #expect(local.syncStatus == "conflict")
        #expect(local.confirmedContentHash != "other-device-hash")
        #expect(try h.store.noteConflict(noteId: noteId)?.serverContentHash == "other-device-hash")
    }

    /// Should not fire: create H1 landed, the reply was lost, and the user edited to
    /// H2. The retried create finds its own H1 and is done; the queued update then
    /// uploads H2 over exactly that version. No conflict.
    @Test @MainActor func aRetriedCreateUploadsWordsEditedAfterItLanded() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.landWithReplyLost(Self.isCreateInsert)
        let landed = try #require(h.fake.note(noteId))
        try h.edit(noteId, html: "<p>Fake edit after the lost reply</p>")
        h.fake.clearLog()

        let result = try await h.runDrain(concurrency: 1)

        #expect(result.conflicts == 0)
        let local = try h.local(noteId)
        #expect(h.fake.note(noteId)?.contentHash == local.contentHash)
        #expect(local.syncStatus == "synced")
        #expect(try h.store.queueEntries().isEmpty)
        let patch = try #require(h.fake.restRequests.first { $0.method == "PATCH" })
        #expect(patch.query.contains { $0.0 == "updated_at" && $0.1 == "eq.\(landed.updatedAt)" })
    }

    /// A row with no content hash is never adopted.
    @Test @MainActor func aRetriedCreateFailsClosedOnARowWithNoHash() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.landWithReplyLost(Self.isCreateInsert)
        h.fake.otherDeviceEdits(noteId, hash: "")

        let result = try await h.runDrain(concurrency: 1)

        #expect(result.blocked == 1)
        #expect(result.processed == 0)
        #expect(try h.local(noteId).lastSyncedAt == nil)
    }

    // MARK: Rebuilds

    /// A pin rebuild confirms the hash it sent, so the note does not sit pending with
    /// an empty queue.
    @Test func aPinRebuildConfirmsTheHashItSent() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.runDrain()
        try h.writeDirectly { try $0.execute(sql: "UPDATE notes SET confirmedContentHash = NULL WHERE id = ?", arguments: [noteId]) }
        h.fake.otherDeviceDeletes(noteId)
        try SyncKit.pin(h.store, noteId: noteId, at: h.clock)

        _ = try await h.runDrain()

        let local = try h.local(noteId)
        #expect(local.syncStatus == "synced")
        #expect(local.confirmedContentHash == local.contentHash)
        #expect(try h.store.queueEntries().isEmpty)
    }

    /// The rebuild's insert lands and its reply is lost. The next drain finds the row
    /// and does not rebuild again, but the note's tag links still reach the server.
    @Test @MainActor func aRebuildWhoseReplyIsLostKeepsItsTagLinks() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        let tag = LowercaseUUID(UUID())
        try h.store.createTag(id: tag, name: "Fake", color: "gold", at: h.clock)
        try h.store.addTagToNote(noteId: LowercaseUUID(noteId)!, tagId: tag, at: h.clock)
        try await h.runDrain()
        h.fake.otherDeviceDeletes(noteId)
        #expect(h.fake.noteTags.isEmpty)
        try h.edit(noteId, html: "<p>Fake edit</p>")

        try await h.landWithReplyLost(Self.isCreateInsert)
        #expect(h.fake.note(noteId) != nil)
        _ = try await h.runDrain(concurrency: 1)

        #expect(h.fake.noteTags.contains { $0.noteId == noteId && $0.tagId == tag.value })
        #expect(try h.store.queueEntries().isEmpty)
    }

    // MARK: Metadata on a successful update

    /// Another device pinned the note. This device's next content write takes the pin
    /// from the returned row instead of keeping stale metadata until a pull.
    @Test func anUpdateTakesMetadataAnotherDeviceChanged() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.runDrain()
        h.fake.otherDevicePins(noteId)
        try h.edit(noteId, html: "<p>Fake edit</p>")

        let result = try await h.runDrain()

        #expect(result.conflicts == 0)
        #expect(try h.local(noteId).pinned == true)
        #expect(try h.local(noteId).syncStatus == "synced")
    }

    // MARK: Sessions

    /// Another account's stored session has expired. Nothing is sent, not even a
    /// refresh: its user is checked before the session is read for a token.
    @Test func anotherUsersExpiredSessionIsNeverRefreshed() async throws {
        let h = try await WriteHarness.make()
        _ = try h.createNote()
        let transport = try h.transport()
        h.fake.nextSessionLifetime = -120
        try await h.signIn(other: true)
        h.fake.clearLog()

        let drain = SyncDrain(store: h.store, transport: transport, policy: .immediate, now: { Kit.now })
        let result = try await drain.drain()

        #expect(result.untouched == 1)
        #expect(h.fake.requests.isEmpty)
    }

    /// Two sends in one batch both meet a 401. The first refreshes. The second sees the
    /// same account with a new token, and retries once with it: no second refresh, and
    /// no `accountChanged`.
    @Test @MainActor func aSiblingSendAfterARefreshRetriesWithTheNewToken() async throws {
        let h = try await WriteHarness.make()
        let first = try h.createNote(), second = try h.createNote()
        let oldToken = try #require(h.accessToken)
        h.fake.expire(token: oldToken)
        let secondRead = h.fake.hold { $0.method == "GET" && $0.rawQuery.contains(second) && $0.token == oldToken }
        let firstInsert = h.fake.hold { Self.isCreateInsert($0) && $0.body.range(of: Data(first.utf8)) != nil }
        h.fake.clearLog()

        let running = Task { try await h.runDrain(concurrency: 2) }
        await secondRead.untilArrived()
        await firstInsert.untilArrived() // The first has refreshed and retried.
        secondRead.open()
        try await Task.sleep(for: .milliseconds(200))
        firstInsert.open()
        let result = try await running.value

        #expect(result.processed == 2)
        #expect(result.untouched == 0)
        #expect(h.fake.requests.filter { $0.path == "/auth/v1/token" }.count == 1)
        #expect(h.fake.note(first) != nil)
        #expect(h.fake.note(second) != nil)
    }
}
