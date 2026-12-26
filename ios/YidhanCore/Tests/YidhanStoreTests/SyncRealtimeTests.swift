import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// 168-4: what realtime does. Tests are named after the web tests they mirror where
// there is one (`offlineNotes.test.ts`, `noteTagSync.test.ts`). Every id, name and
// ciphertext is fake.

@Suite("Realtime applies")
struct SyncRealtimeTests {
    // upsertNoteFromServer: 'should insert new note from server'
    @Test func insertsANewNoteFromTheServerAsSyncedWithItsHashConfirmed() async throws {
        let h = try await WriteHarness.make()
        let id = h.serverNote(pinned: true)
        let (engine, source, log) = try await h.realtimeEngine()
        source.send(try h.upsertEvent(id))
        await engine.settle()
        #expect(log.outcomes == [.applied(.applied)])
        let row = try h.local(id)
        let server = try #require(h.fake.note(id))
        #expect(row.syncStatus == "synced")
        #expect(row.pinned)
        #expect(row.contentHash == server.contentHash)
        #expect(row.confirmedContentHash == server.contentHash)
        #expect(row.serverUpdatedAtRaw == server.updatedAt)
        #expect(row.lastSyncedAt == ServerTimestamp.milliseconds(server.updatedAt))
    }

    // upsertNoteFromServer: 'should update existing synced note from server'
    @Test func updatesASyncedNoteFromTheServer() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.syncedLocalNote()
        try h.otherDeviceWrites(id, title: "Fake other title", html: "<p>Fake other words</p>")
        #expect(try h.store.applyRealtimeNote(try h.serverRow(id)) == .applied)
        #expect(try h.decrypted(id).title == "Fake other title")
        #expect(try h.decrypted(id).content == "<p>Fake other words</p>")
        #expect(try h.local(id).syncStatus == "synced")
    }

    // upsertNoteFromServer: 'should not create sync queue entries (server → local path)'
    @Test func anUpsertQueuesNothing() async throws {
        let h = try await WriteHarness.make()
        let id = h.serverNote()
        try h.store.applyRealtimeNote(try h.serverRow(id))
        #expect(try h.queueSnapshot().isEmpty)
    }

    // deleteNoteFromServer: 'should remove note and tag associations from IndexedDB when
    // local state is clean'
    @Test func aDeleteOfASyncedNoteRemovesItItsLinksAndTheirQueuedWrites() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.syncedLocalNote()
        let other = try await h.syncedLocalNote()
        let tag = h.serverTag(), otherTag = h.serverTag()
        try h.seedSyncedTag(tag)
        try h.seedSyncedTag(otherTag)
        try h.seedLink(id, tag)
        try h.seedLink(other, tag)
        try SyncKit.addTag(h.store, noteId: id, tagId: otherTag)
        let keptEntry = try SyncKit.addTag(h.store, noteId: other, tagId: otherTag)
        h.fake.otherDeviceDeletes(id)
        #expect(try h.store.applyRealtimeNoteDelete(id: id, at: h.clock) == .applied)
        #expect(try h.store.note(id: LowercaseUUID(id)!) == nil)
        #expect(try h.localLinks() == ["\(other):\(tag)"])
        #expect(try h.queueSnapshot().map(\.clientMutationId) == [keptEntry])
    }

    // deleteNoteFromServer: 'should preserve notes with unsynced work and mark them as
    // conflicts'
    @Test func aDeleteOfAPendingNoteMarksItAsADeleteConflict() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.deleteConflict()
        let conflict = try #require(try h.store.noteConflict(noteId: id))
        #expect(conflict.serverDeleted)
        #expect(conflict.serverEncryptedPayload == nil)
        #expect(try h.local(id).syncStatus == "conflict")
    }

    @Test func aDeleteReplacesAContentConflictWhoseServerRowIsGone() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict()
        h.fake.otherDeviceDeletes(id)
        #expect(try h.store.applyRealtimeNoteDelete(id: id, at: h.clock) == .conflictRecorded)
        #expect(try h.store.noteConflict(noteId: id)?.serverDeleted == true)
        #expect(try h.decrypted(id).content == "<p>Fake local words</p>")
    }

    @Test func realtimeNeverMovesAPullCursor() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.syncedLocalNote()
        try await h.pull()
        let notes = try h.cursorRow("notes"), tags = try h.cursorRow("tags")
        try h.otherDeviceWrites(id)
        try h.store.applyRealtimeNote(try h.serverRow(id))
        let fresh = h.serverNote()
        try h.store.applyRealtimeNote(try h.serverRow(fresh))
        let tag = h.serverTag(name: "Fake realtime tag")
        try h.store.applyRealtimeTag(ServerTagVersion(id: tag, name: "Fake realtime tag", color: "gold", createdAt: "2026-12-14T03:59:00Z", updatedAt: "2026-12-14T03:59:00Z"), owner: Kit.testUser.value)
        try h.store.applyRealtimeNoteDelete(id: fresh, at: h.clock)
        #expect(try h.cursorRow("notes") == notes)
        #expect(try h.cursorRow("tags") == tags)
    }

    // upsertTagFromServer / deleteTagFromServer
    @Test func aTagUpsertStoresOrRenamesASyncedTagAndADeleteRemovesItWithItsLinks() async throws {
        let h = try await WriteHarness.make()
        let note = try await h.syncedLocalNote()
        let tag = h.serverTag(name: "Fake first name")
        #expect(try h.store.applyRealtimeTag(ServerTagVersion(id: tag, name: "Fake first name", color: "gold", createdAt: "2026-12-14T03:10:00Z", updatedAt: "2026-12-14T03:10:00Z"), owner: Kit.testUser.value) == .applied)
        #expect(try h.localTag(tag)?.name == "Fake first name")
        #expect(try h.store.applyRealtimeTag(ServerTagVersion(id: tag, name: "Fake second name", color: "sage", createdAt: "2026-12-14T03:10:00Z", updatedAt: "2026-12-14T03:20:00Z"), owner: Kit.testUser.value) == .applied)
        #expect(try h.localTag(tag)?.name == "Fake second name")
        #expect(try h.localTag(tag)?.color == "sage")
        // The same name and colour again: an echo, not rewritten.
        #expect(try h.store.applyRealtimeTag(ServerTagVersion(id: tag, name: "Fake second name", color: "sage", createdAt: "2026-12-14T03:10:00Z", updatedAt: "2026-12-14T03:20:00Z"), owner: Kit.testUser.value) == .unchanged)
        // An older rename that waited behind a newer one.
        #expect(try h.store.applyRealtimeTag(ServerTagVersion(id: tag, name: "Fake first name", color: "gold", createdAt: "2026-12-14T03:10:00Z", updatedAt: "2026-12-14T03:10:00Z"), owner: Kit.testUser.value) == .stale)

        try h.seedLink(note, tag)
        let otherNote = try await h.syncedLocalNote()
        try SyncKit.addTag(h.store, noteId: otherNote, tagId: tag)
        #expect(try h.store.applyRealtimeTagDelete(id: tag) == .applied)
        #expect(try h.localTag(tag) == nil)
        #expect(try h.localLinks().isEmpty)
        #expect(try h.queueSnapshot().isEmpty)
        #expect(try h.store.applyRealtimeTagDelete(id: tag) == .notHeld)
    }

    // Review finding 7 on #350: an echo returned `.unchanged` before the time check and
    // left the stamp where it was, so a delayed older rename then replaced the newer name.
    @Test func aNewerEchoMovesTheStampSoADelayedOlderRenameIsStale() async throws {
        let h = try await WriteHarness.make()
        let tag = h.serverTag(name: "Fake first")
        func version(_ name: String, _ at: String) -> ServerTagVersion {
            ServerTagVersion(id: tag, name: name, color: "gold", createdAt: "2026-12-14T03:00:00Z", updatedAt: at)
        }
        #expect(try h.store.applyRealtimeTag(version("Fake first", "2026-12-14T03:00:00Z"), owner: Kit.testUser.value) == .applied)
        // Renamed away and back on another device; the rename back arrives first.
        #expect(try h.store.applyRealtimeTag(version("Fake first", "2026-12-14T03:30:00Z"), owner: Kit.testUser.value) == .unchanged)
        #expect(try h.store.applyRealtimeTag(version("Fake second", "2026-12-14T03:20:00Z"), owner: Kit.testUser.value) == .stale)
        #expect(try h.localTag(tag)?.name == "Fake first")
    }

    // Review finding 8 on #350: the schema gate, on each new path.
    @Test func aDatabaseBehindTheAppStopsRealtimeStartApplyAndHydration() async throws {
        let h = try await WriteHarness.make()
        let (engine, source, log) = try await h.realtimeEngine()
        h.store.schemaGate.update(.databaseBehind(appliedVersion: 0, requiredVersion: 1))

        source.send(try h.upsertEvent(h.serverNote()))
        await engine.settle()
        #expect(log.outcomes.count == 1)
        #expect(log.outcomes.first != .applied(.applied))
        #expect(try h.storeSnapshot().isEmpty)

        let fresh = FakeRealtimeSource()
        await #expect(throws: LocalNoteDatabase.Failure.databaseBehind(appliedVersion: 0, requiredVersion: 1)) {
            try await engine.startRealtime(source: fresh, links: try h.server())
        }
        #expect(fresh.subscribeCount == 0)

        h.fake.clearLog()
        await #expect(throws: LocalNoteDatabase.Failure.databaseBehind(appliedVersion: 0, requiredVersion: 1)) {
            try await engine.hydrate()
        }
        #expect(h.fake.restRequests.isEmpty)
        #expect(try h.store.hydrationStatus() == nil)
    }

    // noteTagSync: 'makes an added tag visible in two isolated client stores ...'
    @Test func aLinkEventReconcilesThatNotesLinksAddingAndRemoving() async throws {
        let h = try await WriteHarness.make()
        let note = try await h.syncedLocalNote()
        let otherNote = try await h.syncedLocalNote()
        let added = h.serverTag(), removed = h.serverTag(), untouched = h.serverTag()
        for tag in [added, removed, untouched] { try h.seedSyncedTag(tag) }
        try h.seedLink(note, removed)
        try h.seedLink(otherNote, untouched)
        h.serverLink(note, added)
        let (engine, source, log) = try await h.realtimeEngine()
        source.send(.noteTagsChanged(noteId: note))
        await engine.settle()
        #expect(log.outcomes == [.applied(.links(added: 1, removed: 1))])
        #expect(try h.localLinks() == ["\(note):\(added)", "\(otherNote):\(untouched)"])
        #expect(try h.queueSnapshot().isEmpty)
    }

    // The pull's rule for a pending link that was sent, for the event's note alone.
    @Test func aLinkEventMarksASentLinkSyncedOnThatNoteOnly() async throws {
        let h = try await WriteHarness.make()
        let note = try await h.syncedLocalNote()
        let otherNote = try await h.syncedLocalNote()
        let tag = h.serverTag()
        try h.seedSyncedTag(tag)
        try h.seedLink(note, tag, status: "pending")
        try h.seedLink(otherNote, tag, status: "pending")
        #expect(try h.store.applyRealtimeNoteLinks(noteId: note, links: [ServerNoteTagRow(noteId: note, tagId: tag)], at: h.clock) == .links(added: 0, removed: 0))
        for link in try h.store.noteTagLinks() {
            #expect(link.syncStatus == (link.noteId == note ? "synced" : "pending"))
        }
        // Another device removes it.
        #expect(try h.store.applyRealtimeNoteLinks(noteId: note, links: [], at: h.clock) == .links(added: 0, removed: 1))
        #expect(try h.localLinks() == ["\(otherNote):\(tag)"])
    }

    @Test func aLinkReadThatFailsAppliesNothing() async throws {
        let h = try await WriteHarness.make()
        let note = try await h.syncedLocalNote()
        let tag = h.serverTag()
        try h.seedSyncedTag(tag)
        try h.seedLink(note, tag)
        h.fake.script(.pgError(503, code: "PGRST000", message: "fake outage")) { $0.table == "note_tags" && $0.method == "GET" }
        let (engine, source, log) = try await h.realtimeEngine()
        source.send(.noteTagsChanged(noteId: note))
        await engine.settle()
        guard case .failed = try #require(log.outcomes.first) else {
            Issue.record("Expected a failed outcome, got \(log.outcomes)")
            return
        }
        #expect(try h.localLinks() == ["\(note):\(tag)"])
    }

    @Test func aStartedSourceIsCancelledByStopAndCanStartAgain() async throws {
        let h = try await WriteHarness.make()
        let (engine, source, log) = try await h.realtimeEngine()
        #expect(source.isOpen)
        #expect(engine.isRealtimeActive)
        engine.stop()
        await engine.realtimeSettled()
        #expect(!source.isOpen)
        try await engine.startRealtime(source: source, links: try h.server())
        #expect(source.subscribeCount == 2)
        let id = h.serverNote()
        source.send(try h.upsertEvent(id))
        await engine.settle()
        #expect(log.outcomes == [.applied(.applied)])
    }

    // Review finding 4 on #350: the stop's cancel ran in a task nobody waited for, so a
    // start right after it (lock, then unlock) lost its new subscription to the old
    // cancel while `isRealtimeActive` stayed true.
    @Test func aStopFollowedAtOnceByAStartKeepsTheNewSubscription() async throws {
        let h = try await WriteHarness.make()
        let (engine, source, log) = try await h.realtimeEngine()
        source.cancelDelay = .milliseconds(80)
        engine.stopRealtime()
        try await engine.startRealtime(source: source, links: try h.server())
        await engine.realtimeSettled()
        try await Task.sleep(for: .milliseconds(120))
        #expect(source.isOpen)
        #expect(engine.isRealtimeActive)
        let id = h.serverNote()
        source.send(try h.upsertEvent(id))
        await engine.settle()
        #expect(log.outcomes == [.applied(.applied)])
    }

    @Test func twoOverlappingStartsLeaveOneOpenSubscription() async throws {
        let h = try await WriteHarness.make()
        let (engine, source, log) = try await h.realtimeEngine()
        source.cancelDelay = .milliseconds(30)
        let server = try h.server()
        async let first: Int = engine.startRealtime(source: source, links: server)
        async let second: Int = engine.startRealtime(source: source, links: server)
        _ = try await (first, second)
        await engine.realtimeSettled()
        try await Task.sleep(for: .milliseconds(60))
        #expect(source.isOpen)
        #expect(engine.isRealtimeActive)
        source.send(try h.upsertEvent(h.serverNote()))
        await engine.settle()
        #expect(log.outcomes == [.applied(.applied)])
    }

    @Test func aSourceThatCannotSubscribeLeavesRealtimeOff() async throws {
        let h = try await WriteHarness.make()
        let engine = try h.engine()
        let source = FakeRealtimeSource()
        source.failSubscribe = true
        await #expect(throws: SyncFailure.self) { try await engine.startRealtime(source: source, links: try h.server()) }
        #expect(!engine.isRealtimeActive)
    }

    @Test func eventsWaitWhileSyncIsPausedAndApplyOnResume() async throws {
        let h = try await WriteHarness.make()
        let (engine, source, log) = try await h.realtimeEngine()
        engine.pauseSync()
        let id = h.serverNote()
        source.send(try h.upsertEvent(id))
        try await Task.sleep(for: .milliseconds(30))
        #expect(log.outcomes.isEmpty)
        engine.resumeSync()
        await engine.settle()
        #expect(log.outcomes == [.applied(.applied)])
    }
}
