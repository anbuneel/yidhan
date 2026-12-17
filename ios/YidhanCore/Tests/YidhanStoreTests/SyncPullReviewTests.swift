import Foundation
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// Cases found by the second review of PR 348 (168-3). Each failed before its fix,
// except the stop-after-the-pull case, which covers a path that already held.

@Suite("Sync pulls: review cases")
struct SyncPullReviewTests {
    private static func isCreateInsert(_ request: WriteRequest) -> Bool {
        request.method == "POST" && request.path == "/rest/v1/notes"
    }

    private static func isNotesData(_ request: WriteRequest) -> Bool {
        request.table == "notes" && request.value("select") == "*"
    }

    // MARK: Stop, then sync again

    /// After `stop()`, the next `fullSync()` starts a fresh run: it does not join the
    /// stopped one, and it does not wait for the stopped run's held request.
    @Test func aFullSyncAfterAStopStartsFreshAndSyncs() async throws {
        let h = try await WriteHarness.make()
        let pulled = h.serverNote()
        let engine = try h.engine()
        let held = h.fake.hold(when: Self.isNotesData)

        let first = Task { try await engine.fullSync() }
        await held.untilArrived()
        engine.stop()
        let local = try h.createNote()
        let second = Task { try await engine.fullSync() }
        // A safety valve: if the new run waits on the held reply, it is let go after
        // 30 seconds and the test fails on `released`. Cancelling the valve must not open
        // it, so a cancelled sleep returns.
        let released = StopFlag()
        let valve = Task {
            guard (try? await Task.sleep(for: .seconds(30))) != nil else { return }
            released.set()
            held.open()
        }
        let result = try await second.value
        valve.cancel()

        #expect(!released.isSet)
        #expect(result.pull?.pulledNotes == 1)
        #expect(result.push?.processed == 1)
        #expect(try h.store.note(id: LowercaseUUID(pulled)!) != nil)
        #expect(h.fake.note(local) != nil)
        // Lets the stopped run's reply go, so `first` ends even if the stop did not end it.
        held.open()
        if let stopped = try? await first.value { #expect(stopped.stopped) }
    }

    /// A stop after the pull finished and before the push sends anything: no write.
    @Test func aStopAfterThePullAndBeforeThePushSendsNothing() async throws {
        let h = try await WriteHarness.make()
        h.serverNote()
        let local = try h.createNote()
        let engine = try h.engine()
        engine.afterPull = { engine.stop() }
        h.fake.clearLog()

        let result = try await engine.fullSync()

        #expect(result.pull?.pulledNotes == 1)
        #expect(result.push == nil)
        #expect(result.pushSkipped == .stopped)
        #expect(h.fake.restRequests.allSatisfy { $0.method == "GET" && $0.isPullRead })
        #expect(h.fake.note(local) == nil)
        #expect(try h.local(local).syncStatus == "pending")
    }

    // MARK: The cursor and skipped rows

    /// A retried create: the insert landed, the reply was lost, and another device
    /// pinned the note. The pull skips the row (a create is queued), so its cursor stays
    /// below it. The push settles the create from the server's stamp; the next pull
    /// reads the row again and takes the pin.
    @Test @MainActor func aSkippedNoteHoldsTheCursorUntilItSettlesAndIsApplied() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.landWithReplyLost(Self.isCreateInsert)
        h.fake.otherDevicePins(noteId)
        let pinned = try #require(h.fake.note(noteId))
        let later = h.serverNote()

        let first = try await h.pull()
        #expect(first.pulledNotes == 1)
        #expect(try h.store.pullCursors().notes < ServerTimestamp.milliseconds(pinned.updatedAt)!)
        let push = try await h.runDrain()
        #expect(push.processed == 1)
        #expect(try h.local(noteId).syncStatus == "synced")
        #expect(try h.local(noteId).pinned == false)

        try await h.pull()

        #expect(try h.local(noteId).pinned == true)
        #expect(try h.store.note(id: LowercaseUUID(later)!) != nil)
    }

    /// The same for a tag: a retried tag create that finds the tag, renamed on another
    /// device. `createTag`'s exists path marks it synced under its old name; the next
    /// pull must still read the row and take the rename.
    @Test func aSkippedTagHoldsTheCursorUntilItSettlesAndIsApplied() async throws {
        let h = try await WriteHarness.make()
        let tagId = LowercaseUUID(SyncKit.id())!
        try h.store.createTag(id: tagId, name: "Fake tag", color: "gold", at: h.clock)
        let stamp = h.fake.nextStamp()
        h.fake.putTag(FakeWriteServer.TagRow(userId: Kit.testUser.value, id: tagId.value, name: "Renamed elsewhere", color: "gold", createdAt: stamp, updatedAt: stamp))

        try await h.pull()
        #expect(try h.store.pullCursors().tags < ServerTimestamp.milliseconds(stamp)!)
        let push = try await h.runDrain()
        #expect(push.processed == 1)
        #expect(try h.localTag(tagId.value)?.name == "Fake tag")

        try await h.pull()

        #expect(try h.localTag(tagId.value)?.name == "Renamed elsewhere")
    }

    // MARK: Paging

    /// Page 1 is read; another device then edits a row already read and a row not yet
    /// read. Paged on `id`, page 2 returned only the second, whose newer time moved the
    /// cursor past the first edit. Paged on `(updated_at, id)`, both edits come after
    /// the key and are read.
    @Test func aWriteBehindTheKeyBetweenPagesIsStillPulled() async throws {
        let h = try await WriteHarness.make()
        let ids = ["01", "02", "03"].map { "\($0)000000-0000-4000-8000-000000000000" }
        for id in ids { h.serverNote(id: id) }
        let edited = StopFlag()
        h.fake.beforeHandling = { request in
            if Self.isNotesData(request), request.value("or") != nil || request.value("id") != nil, !edited.isSet {
                edited.set()
                h.fake.otherDeviceEdits(ids[0], hash: "edit-behind-the-key")
                h.fake.otherDeviceEdits(ids[2], hash: "edit-ahead-of-the-key")
            }
        }

        try await h.pull(pageSize: 2)
        h.fake.beforeHandling = nil
        try await h.pull(pageSize: 2)

        #expect(edited.isSet)
        #expect(try h.local(ids[0]).confirmedContentHash == "edit-behind-the-key")
        #expect(try h.local(ids[2]).confirmedContentHash == "edit-ahead-of-the-key")
    }

    // MARK: Deletions and link work

    /// A note the server deleted goes with its link rows and its queued link writes,
    /// which could only fail with 23503 now.
    @Test func aNoteTheServerDeletedTakesItsLinksAndQueuedLinkWritesWithIt() async throws {
        let h = try await WriteHarness.make()
        let noteId = try await h.syncedLocalNote()
        let kept = try await h.syncedLocalNote()
        let linked = SyncKit.id(), queued = SyncKit.id()
        try h.seedSyncedTag(linked, name: "Linked")
        try h.seedSyncedTag(queued, name: "Queued")
        h.serverTag(id: linked, name: "Linked")
        h.serverTag(id: queued, name: "Queued")
        try h.seedLink(noteId, linked)
        h.serverLink(noteId, linked)
        try SyncKit.addTag(h.store, noteId: noteId, tagId: queued)
        try SyncKit.addTag(h.store, noteId: kept, tagId: queued)
        h.fake.otherDeviceDeletes(noteId)

        let result = try await h.pull()

        #expect(result.deletedNotes == 1)
        #expect(try h.store.note(id: LowercaseUUID(noteId)!) == nil)
        #expect(try h.localLinks().allSatisfy { !$0.hasPrefix(noteId) })
        #expect(try h.queueSnapshot().map(\.entityId) == ["\(kept):\(queued)"])
    }

    // MARK: The same-version skip

    /// A create settled from the server's stamp alone, after another device pinned and
    /// trashed the note: the row matches on version and hash but not on metadata, so the
    /// pull rewrites it.
    @Test @MainActor func aSettledCreateTakesMetadataChangedElsewhere() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.landWithReplyLost(Self.isCreateInsert)
        h.fake.otherDevicePins(noteId)
        var row = try #require(h.fake.note(noteId))
        row.deletedAt = row.updatedAt
        h.fake.put(row)
        let push = try await h.runDrain()
        #expect(push.processed == 1)
        #expect(try h.local(noteId).pinned == false)

        try await h.pull()

        let local = try h.local(noteId)
        #expect(local.pinned == true)
        #expect(local.deletedAt == ServerTimestamp.milliseconds(row.updatedAt))
        #expect(local.updatedAt == ServerTimestamp.milliseconds(row.displayUpdatedAt ?? row.updatedAt))
    }
}
