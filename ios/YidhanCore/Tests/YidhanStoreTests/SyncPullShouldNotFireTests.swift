import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// Where a pull must not fire (168-3): over unsynced work, over a conflict, after a
// failed page, with plaintext, for the wrong account, mid-stop, and never into the queue.

@Suite("Sync pulls: should not fire")
struct SyncPullShouldNotFireTests {
    // MARK: Unsynced work

    /// A queued write for a synced note (a pin) keeps the pull off the note, its
    /// metadata and its tags.
    @Test func aPullWhileTheQueueHoldsAWriteLeavesTheNoteItsMetadataAndItsTags() async throws {
        let h = try await WriteHarness.make()
        let noteId = try await h.syncedLocalNote()
        let kept = SyncKit.id(), added = SyncKit.id()
        try h.seedSyncedTag(kept)
        h.serverTag(id: kept)
        h.serverTag(id: added, name: "Added")
        try h.seedLink(noteId, kept)
        try SyncKit.pin(h.store, noteId: noteId)
        let before = try h.local(noteId)
        let queueBefore = try h.queueSnapshot()
        #expect(before.syncStatus == "synced")
        // Another device edits and pins the note, drops one tag and adds another.
        h.fake.otherDeviceEdits(noteId)
        h.fake.otherDevicePins(noteId)
        h.serverLink(noteId, added)

        let result = try await h.pull()

        #expect(result.pulledNotes == 0)
        #expect(try h.local(noteId) == before)
        #expect(try h.localLinks() == ["\(noteId):\(kept)"])
        #expect(try h.queueSnapshot() == queueBefore)
    }

    /// A blocked entry is unsynced work too.
    @Test func aBlockedEntryAlsoKeepsThePullOffTheNote() async throws {
        let h = try await WriteHarness.make()
        let noteId = try await h.syncedLocalNote()
        let mutation = try SyncKit.pin(h.store, noteId: noteId)
        try SyncKit.setEntry(h.store, mutation, status: "blocked")
        let before = try h.local(noteId)
        h.fake.otherDeviceEdits(noteId)

        try await h.pull()

        #expect(try h.local(noteId) == before)
    }

    /// A note deleted here and still queued for its server delete is not brought back.
    @Test func aLocallyDeletedNoteWithItsDeleteQueuedIsNotBroughtBack() async throws {
        let h = try await WriteHarness.make()
        let noteId = try await h.syncedLocalNote()
        try h.writeDirectly { db in try db.execute(sql: "DELETE FROM notes WHERE id = ?", arguments: [noteId]) }
        try h.store.enqueue(.delete, entityType: .note, entityId: noteId, payload: "{}", at: h.clock)
        h.fake.otherDeviceEdits(noteId)

        try await h.pull()

        #expect(try h.store.note(id: LowercaseUUID(noteId)!) == nil)
    }

    @Test func aPullNeverAppliesOverAConflictAndKeepsTheConflictRecord() async throws {
        let h = try await WriteHarness.make()
        let noteId = try await h.syncedLocalNote()
        try h.edit(noteId, html: "<p>Local words</p>")
        h.fake.otherDeviceEdits(noteId)
        try await h.runDrain()
        // The server copy is newer than the local edit, so only the conflict keeps it off.
        try h.setLocal(noteId, "localUpdatedAt = 1")
        let conflicted = try h.local(noteId)
        let record = try #require(try h.store.noteConflict(noteId: noteId))
        #expect(conflicted.syncStatus == "conflict")
        h.fake.otherDeviceEdits(noteId, hash: "third-hash", payload: "dGhpcmQtY2lwaGVydGV4dA==")

        let result = try await h.pull()

        #expect(result.pulledNotes == 0)
        #expect(try h.local(noteId) == conflicted)
        #expect(try h.store.noteConflict(noteId: noteId) == record)
    }

    /// The conflict record alone, with the status moved by hand, still keeps it off.
    @Test func aConflictRecordAloneKeepsThePullOffAndOutOfTheScan() async throws {
        let h = try await WriteHarness.make()
        let noteId = try await h.syncedLocalNote()
        try h.edit(noteId, html: "<p>Local words</p>")
        h.fake.otherDeviceEdits(noteId)
        try await h.runDrain()
        try h.setLocal(noteId, "syncStatus = 'synced'")
        let before = try h.local(noteId)
        h.fake.otherDeviceDeletes(noteId)

        let result = try await h.pull()

        #expect(result.deletedNotes == 0)
        #expect(try h.local(noteId) == before)
        #expect(try h.store.noteConflict(noteId: noteId) != nil)
    }

    /// A pending note whose queue entry is gone (a conflict dropped it, say), with a
    /// local edit time older than the server copy, is still left alone.
    @Test func aPendingNoteWithNoQueuedEntryIsStillLeftAlone() async throws {
        let h = try await WriteHarness.make()
        let noteId = try await h.syncedLocalNote()
        try h.edit(noteId, html: "<p>Unsynced words</p>")
        try h.writeDirectly { db in try db.execute(sql: "DELETE FROM syncQueue") }
        try h.setLocal(noteId, "localUpdatedAt = 1")
        let before = try h.local(noteId)
        h.fake.otherDeviceEdits(noteId)

        let result = try await h.pull()

        #expect(result.pulledNotes == 0)
        #expect(try h.local(noteId) == before)
    }

    @Test func aNoteDeletedOnTheServerWithAnUnsyncedEditHereIsNotDeleted() async throws {
        let h = try await WriteHarness.make()
        let noteId = try await h.syncedLocalNote()
        try h.edit(noteId, html: "<p>Unsynced words</p>")
        let before = try h.local(noteId)
        h.fake.otherDeviceDeletes(noteId)

        let result = try await h.pull()

        #expect(result.deletedNotes == 0)
        #expect(try h.local(noteId) == before)
    }

    /// An edit saved while the pull was on the network is seen inside the transaction.
    /// The note stays `pending` with its own hash.
    @Test func aPulledRowNeverMarksANoteSyncedWhenTheLocalHashDiffers() async throws {
        let h = try await WriteHarness.make()
        let noteId = try await h.syncedLocalNote()
        h.fake.otherDeviceEdits(noteId)
        let puller = try h.puller()
        puller.beforeApplying = { try h.edit(noteId, html: "<p>Saved mid-pull</p>") }

        try await puller.pull()

        let after = try h.local(noteId)
        #expect(after.syncStatus == "pending")
        #expect(after.contentHash != "other-device-hash")
        #expect(after.contentHash != after.confirmedContentHash)
        #expect(try Kit.decrypt(after, key: Kit.key()).content.contains("Saved mid-pull"))
    }

    // MARK: Membership

    enum Scan: String, CaseIterable {
        case noteIds, tagIds, links

        func matches(_ request: WriteRequest) -> Bool {
            switch self {
            case .noteIds: return request.table == "notes" && request.value("select") == "id"
            case .tagIds: return request.table == "tags" && request.value("select") == "id"
            case .links: return request.table == "note_tags"
            }
        }
    }

    /// One failed page on any of the three scans, first page or a later one, deletes
    /// nothing on any scan. A clean pull afterwards deletes all three.
    @Test(arguments: Scan.allCases, [false, true])
    func aFailedMembershipPageDeletesNothingOnAnyScan(scan: Scan, laterPage: Bool) async throws {
        let h = try await WriteHarness.make()
        // Enough rows that each scan reads more than one page of two.
        let notes = [try await h.syncedLocalNote(), try await h.syncedLocalNote(), try await h.syncedLocalNote()]
        let tags = (0..<3).map { h.serverTag(id: SyncKit.id(), name: "Tag \($0)") }
        for (note, tag) in zip(notes, tags) { h.serverLink(note, tag) }
        h.serverLink(notes[0], tags[1])
        h.serverLink(notes[0], tags[2])
        h.serverLink(notes[1], tags[2])
        #expect(try await h.pull(pageSize: 2).linksAdded == 6)
        // Another device deletes a note, a tag and a link.
        h.fake.otherDeviceDeletes(notes[2])
        h.fake.otherDeviceDeletesTag(tags[1])
        h.fake.removeLink(FakeWriteServer.Link(userId: Kit.testUser.value, noteId: notes[0], tagId: tags[0]))
        let before = try h.storeSnapshot()
        h.fake.script(.pgError(500, code: "XX000", message: "page failed")) { scan.matches($0) && ($0.value("id") != nil || $0.value("or") != nil) == laterPage }

        let result = try await h.pull(pageSize: 2)

        #expect(result.errors.count == 1)
        #expect(result.deletedNotes == 0 && result.deletedTags == 0 && result.linksRemoved == 0)
        #expect(try h.storeSnapshot() == before)

        let clean = try await h.pull(pageSize: 2)
        #expect(clean.errors.isEmpty)
        #expect(clean.deletedNotes == 1)
        #expect(clean.deletedTags == 1)
        #expect(try h.localLinks() == ["\(notes[0]):\(tags[2])", "\(notes[1]):\(tags[2])"])
    }

    @Test func aNoteDataPageThatFailsAppliesNoneOfItsPages() async throws {
        let h = try await WriteHarness.make()
        for _ in 0..<5 { h.serverNote() }
        h.fake.script(.pgError(500, code: "XX000", message: "page failed")) { $0.table == "notes" && $0.value("select") == "*" && $0.value("or") != nil }

        let result = try await h.pull(pageSize: 2)

        #expect(result.errors.map(\.entity) == [.notes])
        #expect(try h.store.counts().notes == 0)
        #expect(try h.store.pullCursors().notes == 0)
    }

    /// A tag the server deleted goes with its links and its queued link writes, which
    /// could only fail with 23503 now. Kept, the tag stayed with an entry that could
    /// only block (review of #348). A tag with its own queued write is still kept.
    @Test func aTagTheServerDeletedTakesItsLinkWorkWithIt() async throws {
        let h = try await WriteHarness.make()
        let noteId = try await h.syncedLocalNote()
        let queued = SyncKit.id(), unsynced = SyncKit.id(), plain = SyncKit.id()
        for tag in [queued, unsynced, plain] { try h.seedSyncedTag(tag, name: "T \(tag.prefix(4))") }
        try SyncKit.addTag(h.store, noteId: noteId, tagId: queued)
        try h.seedLink(noteId, unsynced, status: "pending")
        let renamed = SyncKit.id()
        try h.seedSyncedTag(renamed, name: "Kept")
        try SyncKit.tagCreate(h.store, tagId: renamed)

        let result = try await h.pull()

        #expect(result.deletedTags == 3)
        for tag in [queued, unsynced, plain] { #expect(try h.localTag(tag) == nil) }
        #expect(try h.localLinks().isEmpty)
        #expect(try h.queueSnapshot().map(\.entityType) == ["tag"])
        #expect(try h.localTag(renamed) != nil)
    }

    // MARK: Links

    /// A link the server dropped goes only when the link, its note and its tag are
    /// synced and no link write is queued.
    @Test func aDroppedLinkIsRemovedOnlyWhenItsNoteAndTagAreSyncedAndNoLinkWriteIsQueued() async throws {
        let h = try await WriteHarness.make()
        let syncedNote = try await h.syncedLocalNote()
        let pendingNote = try await h.syncedLocalNote()
        let tag = SyncKit.id(), pendingTag = SyncKit.id()
        try h.seedSyncedTag(tag)
        try h.seedSyncedTag(pendingTag, name: "Pending tag", status: "pending")
        h.serverTag(id: tag)
        let queuedTag = SyncKit.id()
        try h.seedSyncedTag(queuedTag, name: "Queued link")
        h.serverTag(id: queuedTag, name: "Queued link")
        try h.seedLink(syncedNote, tag)          // goes
        try h.seedLink(pendingNote, tag)         // its note is pending
        try h.seedLink(syncedNote, pendingTag)   // its tag is pending
        try h.seedLink(syncedNote, queuedTag)    // a link write is queued
        try h.store.enqueue(.addTag, entityType: .noteTag, entityId: "\(syncedNote):\(queuedTag)", payload: #"{"noteId":"\#(syncedNote)","tagId":"\#(queuedTag)"}"#, at: h.clock)
        try h.edit(pendingNote, html: "<p>Unsynced</p>")

        let result = try await h.pull()

        #expect(result.linksRemoved == 1)
        #expect(try h.localLinks() == ["\(pendingNote):\(tag)", "\(syncedNote):\(pendingTag)", "\(syncedNote):\(queuedTag)"])
    }

    /// A link write still queued, blocked or not, keeps its link pending, even when the
    /// server lists the link.
    @Test(arguments: ["pending", "blocked"])
    func aPendingLinkWithAQueuedWriteStaysPending(_ entryStatus: String) async throws {
        let h = try await WriteHarness.make()
        let noteId = try await h.syncedLocalNote()
        let tag = h.serverTag()
        try h.seedSyncedTag(tag)
        try h.seedLink(noteId, tag, status: "pending")
        let mutation = try SyncKit.addTag(h.store, noteId: noteId, tagId: tag)
        try SyncKit.setEntry(h.store, mutation, status: entryStatus)
        h.serverLink(noteId, tag)
        let queueBefore = try h.queueSnapshot()

        try await h.pull()

        #expect(try h.store.noteTagLinks().map(\.syncStatus) == ["pending"])
        #expect(try h.queueSnapshot() == queueBefore)
    }

    /// A pending link the server does not list was not confirmed: it stays, pending.
    @Test func aPendingLinkTheServerDoesNotListStaysPending() async throws {
        let h = try await WriteHarness.make()
        let noteId = try await h.syncedLocalNote()
        let tag = h.serverTag()
        try h.seedSyncedTag(tag)
        try h.seedLink(noteId, tag, status: "pending")

        let result = try await h.pull()

        #expect(result.linksRemoved == 0)
        #expect(try h.store.noteTagLinks().map(\.syncStatus) == ["pending"])
    }

    /// A server link for a note this device does not hold is not stored.
    @Test func aLinkForANoteNotStoredHereIsNotAdded() async throws {
        let h = try await WriteHarness.make()
        let tag = h.serverTag()
        let noteId = h.serverNote()
        h.serverLink(noteId, tag)
        h.fake.script(.pgError(500, code: "XX000", message: "notes failed")) { $0.table == "notes" && $0.value("select") == "*" }

        let result = try await h.pull()

        #expect(result.linksAdded == 0)
        #expect(try h.localLinks().isEmpty)
    }

    // MARK: Cursors

    /// The cursor is on `updated_at`, which the database sets on insert, so a note
    /// imported with an old `created_at` still comes down.
    @Test func anOldImportedNoteStillReachesADeviceWhoseCursorIsRecent() async throws {
        let h = try await WriteHarness.make()
        try await h.syncedLocalNote()
        try await h.pull()
        let cursor = try h.store.pullCursors().notes
        #expect(cursor > 0)
        let imported = h.serverNote(createdAt: "2019-03-01T08:00:00+00:00", displayUpdatedAt: "2019-03-02T08:00:00+00:00")
        h.fake.clearLog()

        let result = try await h.pull()

        #expect(h.fake.restRequests.first?.value("updated_at") == "gt.\(ServerTimestamp.isoString(milliseconds: cursor))")
        #expect(result.pulledNotes == 1)
        let stored = try h.local(imported)
        #expect(stored.createdAt == ServerTimestamp.milliseconds("2019-03-01T08:00:00Z"))
        #expect(stored.updatedAt == ServerTimestamp.milliseconds("2019-03-02T08:00:00Z"))
    }

    /// The cursor moves only with a finished pull read. A pending note's times, a
    /// synced row's `lastSyncedAt` and a push acknowledgement do not move it.
    @Test func theCursorIgnoresRowTimesAndPushes() async throws {
        let h = try await WriteHarness.make()
        h.serverNote()
        try await h.pull()
        let cursor = try h.store.pullCursors().notes
        let pending = try h.createNote()
        try h.setLocal(pending, "lastSyncedAt = ?", [Int64.max / 2])
        let synced = try await h.syncedLocalNote()
        try h.setLocal(synced, "lastSyncedAt = ?", [Int64.max / 4])

        #expect(try h.store.pullCursors().notes == cursor)
    }

    /// Codex finding on #348: another device writes after this device's pull and
    /// before its push. The push's newer server time must not move the pull cursor
    /// past that write.
    @Test func aPushDoesNotMoveThePullCursorPastAnotherDevicesWrite() async throws {
        let h = try await WriteHarness.make()
        h.serverNote()
        try await h.pull()
        let between = h.serverNote()
        _ = try await h.syncedLocalNote()

        let result = try await h.pull()

        #expect(result.pulledNotes == 1)
        #expect(try h.store.note(id: LowercaseUUID(between)!) != nil)
    }

    /// The same after a failed notes read: the push in between leaves the cursor where
    /// the last finished read put it.
    @Test func aFailedNotesReadThenAPushStillPullsTheMissedNote() async throws {
        let h = try await WriteHarness.make()
        h.serverNote()
        try await h.pull()
        let missed = h.serverNote()
        h.fake.script(.pgError(500, code: "XX000", message: "notes failed")) { $0.table == "notes" && $0.value("select") == "*" }
        _ = try h.createNote()
        let failed = try await h.engine().fullSync()
        #expect(failed.pull?.errors.first?.entity == .notes)
        #expect(failed.push?.processed == 1)

        try await h.pull()

        #expect(try h.store.note(id: LowercaseUUID(missed)!) != nil)
    }

    /// Codex finding on #348: a row deleted on another device between two pages must
    /// not shift a surviving row out of the scan, or the scan deletes it here.
    @Test func aDeleteBetweenPagesDoesNotDropASurvivingNote() async throws {
        let h = try await WriteHarness.make()
        let ids = ["01", "02", "03"].map { "\($0)000000-0000-4000-8000-000000000000" }
        for id in ids { h.serverNote(id: id) }
        try await h.pull(pageSize: 2)
        // After the first id page, another device deletes the first note.
        let deleted = StopFlag()
        h.fake.beforeHandling = { request in
            if request.table == "notes", request.value("select") == "id", request.value("id") != nil, !deleted.isSet {
                deleted.set()
                h.fake.otherDeviceDeletes(ids[0])
            }
        }

        try await h.pull(pageSize: 2)

        #expect(try h.store.note(id: LowercaseUUID(ids[2])!) != nil)
        #expect(try h.store.note(id: LowercaseUUID(ids[1])!) != nil)
    }

    // MARK: Plaintext and formats

    /// Plaintext on a later page, in the trash: nothing applied, nothing deleted.
    @Test func aPlaintextRowAnywhereAppliesNothingAndDeletesNothing() async throws {
        let h = try await WriteHarness.make()
        let gone = try await h.syncedLocalNote()
        for _ in 0..<3 { h.serverNote() }
        let tag = h.serverTag()
        h.fake.otherDeviceDeletes(gone)
        // An id that sorts last, so it lands on the last page.
        let plaintext = h.serverNote(id: "ffffffff-ffff-4fff-bfff-ffffffffffff", deletedAt: "2026-12-10T00:00:00+00:00", title: "", content: "<p>Plain</p>")
        let before = try h.storeSnapshot()

        await #expect(throws: PullRefusal.plaintextServerNote(id: plaintext)) { try await h.pull(pageSize: 2) }

        #expect(try h.storeSnapshot() == before)
        #expect(try h.localTag(tag) == nil)
    }

    /// A note in an encryption format this build cannot open is stored as it is, so it
    /// shows as a locked note. It is not plaintext and is not dropped.
    @Test func aRowInAnUnknownFormatIsStoredNotDropped() async throws {
        let h = try await WriteHarness.make()
        let id = h.serverNote(encryptionVersion: 99)
        let server = try #require(h.fake.note(id))

        try await h.pull()

        let stored = try h.local(id)
        #expect(stored.encryptionVersion == 99)
        #expect(stored.encryptedPayload == server.encryptedPayload)
        #expect(throws: (any Error).self) { try Kit.decrypt(stored, key: Kit.key()) }
    }

    /// The local table cannot hold plaintext: it has no title or content column, and an
    /// empty ciphertext is refused.
    @Test func theLocalTableCannotHoldAPlaintextRow() async throws {
        let h = try await WriteHarness.make()
        let noteId = try await h.syncedLocalNote()
        #expect(throws: (any Error).self) { try h.setLocal(noteId, "encryptedPayload = ''") }
        #expect(throws: (any Error).self) { try h.setLocal(noteId, "title = 'Plain'") }
    }

    // MARK: Accounts and gates

    /// The first two checks read the editing switch as off. Switch on:
    /// `RealAccountEditingTests`.
    @Test func switchOffAPullForANonTestAccountIsNotBuilt() async throws {
        let h = try await WriteHarness.make()
        let off = TestAccountSetting.none.withSwitchOff
        let unchecked = SupabaseNoteWriteServer(unchecked: h.gateway.client, configuration: h.fake.configuration, urlSession: h.urlSession, userId: Kit.testUser, testAccount: off)
        #expect(throws: LocalNoteDatabase.Failure.editingNotAllowed) { try SyncPuller(store: h.store, server: unchecked, testAccount: off) }
        let other = SupabaseNoteWriteServer(unchecked: h.gateway.client, configuration: h.fake.configuration, urlSession: h.urlSession, userId: Kit.otherUser, testAccount: Kit.testAccount)
        #expect(throws: LocalNoteDatabase.Failure.transportForAnotherUser) { try SyncPuller(store: h.store, server: other, testAccount: Kit.testAccount) }
        // Built around the check, every read still refuses before it is sent.
        await #expect(throws: SyncFailure.writesNotAllowed) { try await unchecked.notesPage(updatedAfter: nil, after: nil, limit: 10) }
        #expect(h.fake.restRequests.isEmpty)
    }

    @Test func aPullWithAnotherUsersStoredSessionSendsNothingAndWritesNothing() async throws {
        let h = try await WriteHarness.make()
        h.serverNote()
        let puller = try h.puller()
        try await h.signIn(other: true)
        h.fake.clearLog()
        let before = try h.storeSnapshot()

        await #expect(throws: SyncFailure.accountChanged) { try await puller.pull() }

        #expect(h.fake.restRequests.isEmpty)
        #expect(try h.storeSnapshot() == before)
    }

    @Test func aPullAgainstADatabaseBehindTheRequiredVersionSendsNothing() async throws {
        let h = try WriteHarness()
        try await h.signIn()
        h.store.schemaGate.update(SchemaGuard.evaluate(appliedVersion: 0))
        let puller = try h.puller()

        await #expect(throws: LocalNoteDatabase.Failure.self) { try await puller.pull() }
        #expect(h.fake.restRequests.isEmpty)
    }

    // MARK: Stops

    /// A lock mid-pull, during the last read: nothing applied, the cursor unmoved.
    @MainActor @Test func aLockMidPullLeavesTheStoreAsItWas() async throws {
        let h = try await WriteHarness.make()
        try await h.syncedLocalNote()
        for _ in 0..<3 { h.serverNote() }
        h.serverTag()
        let before = try h.storeSnapshot()
        let cursor = try h.store.pullCursors()
        let engine = try h.engine()
        let holder = VaultKeyHolder()
        holder.hold(Kit.key(), for: Kit.testUser)
        let observation = engine.stopOnKeyClear(holder)
        let held = h.fake.hold { $0.table == "note_tags" }
        h.fake.clearLog()

        let run = Task { try await engine.fullSync() }
        await held.untilArrived()
        holder.clear()
        held.open()
        let result = try await run.value
        observation.cancel()

        #expect(result.stopped)
        #expect(result.pull?.stopped == true)
        #expect(result.push == nil)
        #expect(try h.storeSnapshot() == before)
        #expect(try h.store.pullCursors() == cursor)
        #expect(!h.fake.restRequests.contains { $0.method != "GET" })
    }

    /// A sign-out mid-pull: the next read finds no session, and nothing is applied.
    @Test func aSignOutMidPullAppliesNothing() async throws {
        let h = try await WriteHarness.make()
        for _ in 0..<3 { h.serverNote() }
        let before = try h.storeSnapshot()
        let puller = try h.puller()
        let held = h.fake.hold { $0.table == "tags" && $0.value("select") == "*" }

        let run = Task { try await puller.pull() }
        await held.untilArrived()
        await h.gateway.signOut()
        h.fake.clearLog()
        held.open()

        await #expect(throws: SyncFailure.sessionEnded) { try await run.value }
        #expect(try h.storeSnapshot() == before)
        #expect(!h.fake.restRequests.contains { $0.isPullRead })
    }

    /// A stop that lands after the reads and just before the transaction applies nothing.
    @Test func aStopJustBeforeTheTransactionAppliesNothing() async throws {
        let h = try await WriteHarness.make()
        h.serverNote()
        let before = try h.storeSnapshot()
        let puller = try h.puller()
        let flag = StopFlag()
        puller.beforeApplying = { flag.set() }

        let result = try await puller.pull(stopped: { flag.isSet })

        #expect(result.stopped)
        #expect(result.pulledNotes == 0)
        #expect(try h.storeSnapshot() == before)
    }

    // MARK: fullSync

    @Test func twoFullSyncCallsAtOnceShareOneRun() async throws {
        let h = try await WriteHarness.make()
        let engine = try h.engine()
        let held = h.fake.hold { $0.table == "notes" && $0.value("select") == "*" }

        let first = Task { try await engine.fullSync() }
        await held.untilArrived()
        let second = Task { try await engine.fullSync() }
        try await Task.sleep(for: .milliseconds(20))
        held.open()
        let a = try await first.value, b = try await second.value

        #expect(a == b)
        #expect(h.fake.restRequests.filter { $0.table == "notes" && $0.value("select") == "*" }.count == 1)
    }

    @Test func aPauseDuringAPullStopsBeforeThePush() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        let engine = try h.engine()
        let held = h.fake.hold { $0.table == "note_tags" }

        let run = Task { try await engine.fullSync() }
        await held.untilArrived()
        engine.pauseSync()
        held.open()
        let result = try await run.value

        #expect(result.pull != nil)
        #expect(result.push == nil)
        #expect(result.pushSkipped == .paused)
        #expect(h.fake.note(noteId) == nil)
        #expect(try h.local(noteId).syncStatus == "pending")
    }

    /// `resumeSync` releases the waiting run but starts no pull of its own, and a call
    /// during a pull joins that pull.
    @Test func resumeDoesNotRunASecondPullOverOneInFlight() async throws {
        let h = try await WriteHarness.make()
        let engine = try h.engine()
        let held = h.fake.hold { $0.table == "notes" && $0.value("select") == "*" }

        let run = Task { try await engine.fullSync() }
        await held.untilArrived()
        engine.pauseSync()
        let joined = Task { try await engine.fullSync() }
        engine.resumeSync()
        try await Task.sleep(for: .milliseconds(20))
        #expect(h.fake.restRequests.count == 1)
        held.open()
        _ = try await run.value
        _ = try await joined.value
        try await Task.sleep(for: .milliseconds(20))

        #expect(h.fake.restRequests.filter { $0.table == "notes" && $0.value("select") == "*" }.count == 1)
        #expect(!engine.isSyncInProgress)
    }

    /// A stop while a run waits on a pause ends it without a request.
    @Test func aStopWhilePausedEndsTheWaitingRunWithNoRequest() async throws {
        let h = try await WriteHarness.make()
        let engine = try h.engine()
        engine.pauseSync()
        let run = Task { try await engine.fullSync() }
        try await Task.sleep(for: .milliseconds(20))

        engine.stop()
        let result = try await run.value

        #expect(result.pushSkipped == .stopped)
        #expect(result.pull == nil)
        #expect(h.fake.restRequests.isEmpty)
    }

    // MARK: The queue

    /// Every path at once (insert, update, skip, delete, tag insert, tag delete, link add,
    /// link remove): the queue is the same after the pull as before.
    @Test func thePullNeverQueuesAWrite() async throws {
        let h = try await WriteHarness.make()
        let updated = try await h.syncedLocalNote()
        let deleted = try await h.syncedLocalNote()
        let pending = try await h.syncedLocalNote()
        try h.edit(pending, html: "<p>Unsynced</p>")
        try SyncKit.pin(h.store, noteId: updated)
        try SyncKit.setEntry(h.store, try SyncKit.mutationId(ofOnlyEntryFor: updated, in: h.store), status: "blocked")
        let goneTag = SyncKit.id(), oldLinkTag = SyncKit.id()
        try h.seedSyncedTag(goneTag, name: "Gone")
        try h.seedSyncedTag(oldLinkTag, name: "Old")
        h.serverTag(id: oldLinkTag, name: "Old renamed")
        try h.seedLink(deleted, oldLinkTag)
        let fresh = h.serverNote()
        let tag = h.serverTag()
        h.serverLink(fresh, tag)
        h.fake.otherDeviceEdits(updated)
        h.fake.otherDeviceDeletes(deleted)
        let queueBefore = try h.queueSnapshot()

        let result = try await h.pull()

        #expect(result.pulledNotes == 1)
        #expect(result.deletedNotes == 1)
        #expect(result.pulledTags == 2)
        #expect(result.deletedTags == 1)
        #expect(result.linksAdded == 1)
        // The deleted note's link goes with the note, not through the link reconcile.
        #expect(result.linksRemoved == 0)
        #expect(try !h.localLinks().contains("\(deleted):\(oldLinkTag)"))
        #expect(try h.queueSnapshot() == queueBefore)
    }
}

final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
