import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// The pull rules (168-3), each named after the web test it mirrors:
// `src/services/syncEngine.pull.test.ts`, `syncEngine.queue.test.ts` (pause),
// `syncEngine.state.test.ts` (cursor reset), `noteTagSync.test.ts` and the
// `upsertNoteFromServer` block of `offlineNotes.test.ts`. They run the real puller and
// server client against the fake PostgREST.

@Suite("Sync pulls")
struct SyncPullTests {
    // MARK: syncEngine.pull.test.ts: pullRemoteChanges behavior

    /// "should apply pulled notes to IndexedDB". Then, as the web test goes on: a synced
    /// note with no confirmed hash forces a full pull, which confirms it; the next pull
    /// is incremental from the cursor.
    @Test func shouldApplyPulledNotesToTheStore() async throws {
        let h = try await WriteHarness.make()
        let id = h.serverNote()
        let server = try #require(h.fake.note(id))

        let result = try await h.pull()

        #expect(result.pulledNotes == 1)
        #expect(result.errors.isEmpty)
        #expect(result.fullNotePull)
        let stored = try h.local(id)
        #expect(stored.encryptedPayload == server.encryptedPayload)
        #expect(stored.encryptionIv == server.encryptionIv)
        #expect(stored.contentHash == server.contentHash)
        #expect(stored.confirmedContentHash == server.contentHash)
        #expect(stored.syncStatus == "synced")
        #expect(stored.serverUpdatedAtRaw == server.updatedAt)

        // A synced note from before hash acknowledgements: no confirmed hash.
        try h.setLocal(id, "confirmedContentHash = NULL")
        for requiresConfirmation in [true, false] {
            h.fake.clearLog()
            let again = try await h.pull()
            let notesRead = try #require(h.fake.restRequests.first)
            #expect(notesRead.table == "notes" && notesRead.value("select") == "*")
            if requiresConfirmation {
                #expect(notesRead.value("updated_at") == nil)
                #expect(again.fullNotePull)
            } else {
                let cursor = ServerTimestamp.isoString(milliseconds: try #require(ServerStamp(server.updatedAt)).milliseconds)
                #expect(notesRead.value("updated_at") == "gt.\(cursor)")
                #expect(!again.fullNotePull)
            }
            #expect(try h.local(id).confirmedContentHash == server.contentHash)
        }
    }

    /// "should reject plaintext notes pulled from the server". iOS fails the whole pull.
    @Test func shouldRejectPlaintextNotesPulledFromTheServer() async throws {
        let h = try await WriteHarness.make()
        let id = h.serverNote(title: "Plaintext", content: "<p>Server content</p>")

        await #expect(throws: PullRefusal.plaintextServerNote(id: id)) { try await h.pull() }
        #expect(try h.store.note(id: LowercaseUUID(id)!) == nil)
    }

    /// "should keep display chronology separate from the sync cursor when pulling notes".
    @Test func shouldKeepDisplayChronologySeparateFromTheSyncCursor() async throws {
        let h = try await WriteHarness.make()
        let id = h.serverNote(createdAt: "2024-01-10T00:00:00+00:00", displayUpdatedAt: "2024-01-12T00:00:00+00:00")
        let server = try #require(h.fake.note(id))

        try await h.pull()

        let stored = try h.local(id)
        let serverTime = try #require(ServerTimestamp.milliseconds(server.updatedAt))
        #expect(stored.createdAt == ServerTimestamp.milliseconds("2024-01-10T00:00:00Z"))
        #expect(stored.updatedAt == ServerTimestamp.milliseconds("2024-01-12T00:00:00Z"))
        #expect(stored.serverUpdatedAt == serverTime)
        #expect(stored.lastSyncedAt == serverTime)
        #expect(try h.store.pullCursors().notes == serverTime)
    }

    /// "should skip notes with pending syncStatus".
    @Test func shouldSkipNotesWithPendingSyncStatus() async throws {
        let h = try await WriteHarness.make()
        let id = try h.createNote()
        let before = try h.local(id)
        h.serverNote(id: id)

        let result = try await h.pull()

        #expect(result.pulledNotes == 0)
        let after = try h.local(id)
        #expect(after == before)
        #expect(after.syncStatus == "pending")
    }

    /// "should delete synced-only notes missing from server membership".
    @Test func shouldDeleteSyncedOnlyNotesMissingFromServerMembership() async throws {
        let h = try await WriteHarness.make()
        let gone = try await h.syncedLocalNote()
        let kept = try h.createNote()
        h.fake.otherDeviceDeletes(gone)

        let result = try await h.pull()

        #expect(result.deletedNotes == 1)
        #expect(try h.store.note(id: LowercaseUUID(gone)!) == nil)
        #expect(try h.store.note(id: LowercaseUUID(kept)!) != nil)
    }

    /// "should return errors when notes pull fails but still process tags".
    @Test func shouldReturnErrorsWhenNotesPullFailsButStillProcessTags() async throws {
        let h = try await WriteHarness.make()
        h.serverNote()
        let tagId = h.serverTag(name: "Work", color: "terracotta")
        h.fake.script(.pgError(500, code: "XX000", message: "notes fetch failed")) { $0.table == "notes" && $0.value("select") == "*" }

        let result = try await h.pull()

        #expect(result.errors.first?.entity == .notes)
        #expect(result.errors.first?.operation == .data)
        #expect(result.pulledNotes == 0)
        #expect(result.pulledTags == 1)
        #expect(try h.localTag(tagId)?.name == "Work")
        #expect(try h.store.counts().notes == 0)
    }

    /// No web test: the web code's `42703` fallback, when `tags` has no `updated_at`.
    @Test func fallsBackToAFullTagPullWhenTagsHaveNoUpdatedAt() async throws {
        let h = try await WriteHarness.make()
        let first = h.serverTag(name: "First")
        try await h.pull()
        let second = h.serverTag(name: "Second")
        h.fake.tagsHaveNoUpdatedAt = true
        h.fake.clearLog()

        let result = try await h.pull()

        let tagReads = h.fake.restRequests.filter { $0.table == "tags" && $0.value("select") == "*" }
        #expect(tagReads.count == 2)
        #expect(tagReads.first?.value("updated_at")?.hasPrefix("gt.") == true)
        #expect(tagReads.last?.value("updated_at") == nil)
        #expect(result.errors.isEmpty)
        #expect(try h.localTag(first) != nil)
        #expect(try h.localTag(second)?.name == "Second")
    }

    // MARK: syncEngine.pull.test.ts: fullSync

    /// "should combine pull and push results".
    @Test func shouldCombinePullAndPushResults() async throws {
        let h = try await WriteHarness.make()
        h.serverNote()
        let local = try h.createNote()

        let result = try await h.engine().fullSync()

        #expect(result.pull?.pulledNotes == 1)
        #expect(result.pull?.errors.isEmpty == true)
        #expect(result.push?.processed == 1)
        #expect(result.pushSkipped == nil)
        #expect(try h.local(local).syncStatus == "synced")
        #expect(h.fake.note(local) != nil)
    }

    /// "reports sync activity until a deferred full sync completes".
    @Test func reportsSyncActivityUntilADeferredFullSyncCompletes() async throws {
        let h = try await WriteHarness.make()
        let engine = try h.engine()
        let held = h.fake.hold { $0.table == "notes" && $0.value("select") == "*" }

        #expect(!engine.isSyncInProgress)
        let run = Task { try await engine.fullSync() }
        await held.untilArrived()
        #expect(engine.isSyncInProgress)
        held.open()
        _ = try await run.value

        #expect(!engine.isSyncInProgress)
    }

    /// "holds queue ownership continuously across the full-sync pull and push phases": a
    /// `processQueue` called during the pull runs only after the full sync's push.
    @Test func holdsQueueOwnershipAcrossTheFullSyncPullAndPushPhases() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        let engine = try h.engine()
        let held = h.fake.hold { $0.table == "notes" && $0.value("select") == "*" }

        let full = Task { try await engine.fullSync() }
        await held.untilArrived()
        let queue = Task { try await engine.processQueue() }
        // The queue run waits: nothing but the held pull read has gone out.
        try await Task.sleep(for: .milliseconds(50))
        #expect(h.fake.restRequests.count == 1)
        held.open()

        let fullResult = try await full.value
        let queueResult = try await queue.value
        #expect(fullResult.push?.processed == 1)
        #expect(queueResult.processed == 0)
        // Every pull read came before the push's first request.
        let requests = h.fake.restRequests
        let lastPullRead = try #require(requests.lastIndex { $0.isPullRead })
        let firstPush = try #require(requests.firstIndex { !$0.isPullRead })
        #expect(lastPullRead < firstPush)
        #expect(h.fake.note(noteId) != nil)
    }

    // MARK: syncEngine.queue.test.ts: pauseSync / resumeSync

    /// "should gate processQueue while paused and release on resume".
    @Test func shouldGateProcessQueueWhilePausedAndReleaseOnResume() async throws {
        let h = try await WriteHarness.make()
        _ = try h.createNote()
        let engine = try h.engine()
        engine.pauseSync()

        let run = Task { try await engine.processQueue() }
        try await Task.sleep(for: .milliseconds(50))
        #expect(h.fake.restRequests.isEmpty)
        #expect(engine.isSyncInProgress)

        engine.resumeSync()
        let result = try await run.value
        #expect(result.processed == 1)
    }

    /// "should be idempotent (double pause does not break resume)".
    @Test func shouldBeIdempotentDoublePauseDoesNotBreakResume() async throws {
        let h = try await WriteHarness.make()
        let engine = try h.engine()
        engine.pauseSync()
        engine.pauseSync()

        let run = Task { try await engine.fullSync() }
        try await Task.sleep(for: .milliseconds(50))
        #expect(h.fake.restRequests.isEmpty)

        engine.resumeSync()
        let result = try await run.value
        #expect(result.pull != nil)
        #expect(result.push != nil)
    }

    /// "should no-op when resuming without pause".
    @Test func shouldNoOpWhenResumingWithoutPause() async throws {
        let h = try await WriteHarness.make()
        let engine = try h.engine()
        engine.resumeSync()
        #expect(!engine.isPaused)
        #expect(!engine.isSyncInProgress)
        #expect(h.fake.restRequests.isEmpty)
    }

    // MARK: syncEngine.state.test.ts: invalidateSyncPullCursors

    /// "resets synced note and tag cursors to the migration sentinel".
    @Test func resetsSyncedNoteAndTagCursorsToTheMigrationSentinel() async throws {
        let h = try await WriteHarness.make()
        let synced = try await h.syncedLocalNote()
        let pending = try h.createNote()
        let tagId = h.serverTag()
        try await h.pull()
        let pendingBefore = try h.local(pending)

        try h.store.invalidatePullCursors()

        #expect(try h.local(synced).lastSyncedAt == LocalNoteDatabase.migrationSyncSentinel)
        #expect(try h.localTag(tagId)?.lastSyncedAt == LocalNoteDatabase.migrationSyncSentinel)
        #expect(try h.local(pending) == pendingBefore)
        h.fake.clearLog()
        try await h.pull()
        // The sentinel is a cursor of one millisecond after 1970: every row is newer.
        #expect(h.fake.restRequests.first?.value("updated_at") == "gt.1970-01-01T00:00:00.001Z")
        #expect(try h.local(synced).lastSyncedAt != LocalNoteDatabase.migrationSyncSentinel)
    }

    // MARK: noteTagSync.test.ts: reconcileNoteTags

    /// "retains local queued removals and never deletes links from a failed listing".
    @Test func retainsLocalQueuedRemovalsAndNeverDeletesLinksFromAFailedListing() async throws {
        let h = try await WriteHarness.make()
        let noteId = try await h.syncedLocalNote()
        let old = SyncKit.id(), journal = SyncKit.id()
        try h.seedSyncedTag(old)
        try h.seedSyncedTag(journal, name: "Journal")
        h.serverTag(id: old)
        h.serverTag(id: journal, name: "Journal")
        try h.seedLink(noteId, old)
        h.fake.script(.pgError(500, code: "XX000", message: "listing failed")) { $0.table == "note_tags" }

        let failed = try await h.pull()
        #expect(failed.errors.contains { $0.entity == .noteTags && $0.operation == .membership })
        #expect(try h.localLinks() == ["\(noteId):\(old)"])

        try h.store.enqueue(.removeTag, entityType: .noteTag, entityId: "\(noteId):\(journal)", payload: #"{"noteId":"\#(noteId)","tagId":"\#(journal)"}"#, at: h.clock)
        h.serverLink(noteId, journal)
        let clean = try await h.pull()

        #expect(clean.linksRemoved == 1)
        #expect(clean.linksAdded == 0)
        #expect(try h.localLinks().isEmpty)
    }

    /// "writes a link once and leaves it alone on later cycles, but still writes one it
    /// does not hold".
    @Test func writesALinkOnceAndLeavesItAloneOnLaterCycles() async throws {
        let h = try await WriteHarness.make()
        let noteId = h.serverNote()
        let journal = h.serverTag(name: "Journal"), poetry = h.serverTag(name: "Poetry")
        h.serverLink(noteId, journal)
        h.serverLink(noteId, poetry)

        #expect(try await h.pull().linksAdded == 2)
        #expect(try await h.pull().linksAdded == 0)

        let letters = h.serverTag(name: "Letters")
        h.serverLink(noteId, letters)
        #expect(try await h.pull().linksAdded == 1)
        #expect(try h.localLinks() == ["\(noteId):\(journal)", "\(noteId):\(poetry)", "\(noteId):\(letters)"])
    }

    /// "leaves the stored link untouched when the server repeats a row it already holds".
    @Test func leavesTheStoredLinkUntouchedWhenTheServerRepeatsARowItAlreadyHolds() async throws {
        let h = try await WriteHarness.make()
        let noteId = try await h.syncedLocalNote()
        let journal = SyncKit.id()
        try h.seedSyncedTag(journal)
        h.serverTag(id: journal)
        try h.seedLink(noteId, journal)
        h.serverLink(noteId, journal)

        let result = try await h.pull()

        #expect(result.linksAdded == 0 && result.linksRemoved == 0)
        let link = try #require(try h.store.noteTagLinks().first)
        #expect(link.syncStatus == "synced")
        #expect(link.lastSyncedAt == 1)
    }

    /// Tagged and synced here, then untagged on another device: the next pull removes it.
    @Test func aTagAddedHereAndRemovedOnAnotherDeviceGoesHereToo() async throws {
        let h = try await WriteHarness.make()
        let noteId = try await h.syncedLocalNote()
        let tag = LowercaseUUID(UUID())
        try h.store.createTag(id: tag, name: "Journal", color: "gold", at: h.clock)
        #expect(try h.store.addTag(tagId: tag, toNote: LowercaseUUID(noteId)!, at: h.clock))
        try await h.runDrain()
        #expect(try await h.pull().linksRemoved == 0)
        #expect(try h.localLinks() == ["\(noteId):\(tag.value)"])
        h.fake.removeLink(FakeWriteServer.Link(userId: Kit.testUser.value, noteId: noteId, tagId: tag.value))

        let result = try await h.pull()

        #expect(result.linksRemoved == 1)
        #expect(try h.localLinks().isEmpty)
        #expect(try h.queueSnapshot().isEmpty)
    }

    /// A pending link with nothing queued that the server lists was sent, so the pull
    /// marks it synced. A later removal on another device then reaches this one.
    @Test func aPendingLinkWithNothingQueuedThatTheServerListsBecomesSynced() async throws {
        let h = try await WriteHarness.make()
        let noteId = try await h.syncedLocalNote()
        let tag = h.serverTag()
        try h.seedSyncedTag(tag)
        try h.seedLink(noteId, tag, status: "pending")
        h.serverLink(noteId, tag)

        let result = try await h.pull()

        #expect(result.linksAdded == 0 && result.linksRemoved == 0)
        let link = try #require(try h.store.noteTagLinks().first)
        #expect(link.syncStatus == "synced")
        #expect(link.lastSyncedAt == LocalNoteDatabase.milliseconds(h.clock))

        h.fake.removeLink(FakeWriteServer.Link(userId: Kit.testUser.value, noteId: noteId, tagId: tag))
        #expect(try await h.pull().linksRemoved == 1)
        #expect(try h.localLinks().isEmpty)
    }

    // MARK: offlineNotes.test.ts: upsertNoteFromServer

    /// "should insert new note from server".
    @Test func shouldInsertNewNoteFromServer() async throws {
        let h = try await WriteHarness.make()
        let id = h.serverNote(pinned: true)
        try await h.pull()
        let stored = try h.local(id)
        #expect(stored.pinned)
        #expect(stored.syncStatus == "synced")
        #expect(stored.userId == Kit.testUser.value)
    }

    /// "should update existing synced note from server".
    @Test func shouldUpdateExistingSyncedNoteFromServer() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.syncedLocalNote()
        h.fake.otherDeviceEdits(id)
        h.fake.otherDevicePins(id)
        let server = try #require(h.fake.note(id))

        let result = try await h.pull()

        #expect(result.pulledNotes == 1)
        let stored = try h.local(id)
        #expect(stored.encryptedPayload == server.encryptedPayload)
        #expect(stored.contentHash == "other-device-hash")
        #expect(stored.confirmedContentHash == "other-device-hash")
        #expect(stored.pinned == server.pinned)
        #expect(stored.serverUpdatedAtRaw == server.updatedAt)
        #expect(stored.syncStatus == "synced")
    }

    /// "should preserve pending syncStatus when server version is newer". iOS goes
    /// further: the newer server copy is not applied at all, so the unsynced words stay.
    @Test func shouldPreservePendingSyncStatusWhenServerVersionIsNewer() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.syncedLocalNote()
        try h.edit(id, html: "<p>Unsynced words</p>")
        let before = try h.local(id)
        h.fake.otherDeviceEdits(id)

        try await h.pull()

        let after = try h.local(id)
        #expect(after == before)
        #expect(after.syncStatus == "pending")
        #expect(try Kit.decrypt(after, key: Kit.key()).content.contains("Unsynced words"))
    }

    /// "should not create sync queue entries (server → local path)".
    @Test func shouldNotCreateSyncQueueEntries() async throws {
        let h = try await WriteHarness.make()
        let noteId = h.serverNote()
        let tagId = h.serverTag()
        h.serverLink(noteId, tagId)

        try await h.pull()

        #expect(try h.store.queueEntries().isEmpty)
        #expect(try h.store.counts().notes == 1)
        #expect(try h.localLinks().count == 1)
    }

    // MARK: The apply rule

    @Test func theApplyRuleNeverPassesUnsyncedWork() {
        let rule = LocalNoteDatabase.shouldApplyServerNote
        #expect(rule(nil, nil, 5, false, false))
        #expect(rule("synced", 10, 5, false, false))
        #expect(!rule("pending", 1, 5, false, false))
        #expect(!rule("conflict", 1, 5, false, false))
        #expect(!rule("synced", 1, 5, true, false))
        #expect(!rule("synced", 1, 5, false, true))
        #expect(!rule(nil, nil, 5, true, false))
    }
}
