import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// 168-4: where realtime must not change anything. Written before the tests of what it
// does (`SyncRealtimeTests.swift`). Every id, name and ciphertext is fake.

@Suite("Realtime: where it should not fire")
struct SyncRealtimeShouldNotFireTests {
    // MARK: Echoes

    @Test func anEchoOfThisDevicesOwnCreateChangesNothing() async throws {
        let h = try await WriteHarness.make()
        let id = try h.createNote()
        try await h.runDrain()
        let before = try h.storeSnapshot()
        let (engine, source, log) = try await h.realtimeEngine()
        source.send(try h.upsertEvent(id))
        await engine.settle()
        #expect(log.outcomes == [.applied(.unchanged)])
        #expect(try h.storeSnapshot() == before)
    }

    @Test func anEchoOfThisDevicesOwnEditChangesNothingThoughTheTriggerMovedTheDisplayDate() async throws {
        let h = try await WriteHarness.make()
        let id = try h.createNote()
        try await h.runDrain()
        try h.edit(id, html: "<p>Fake second words</p>")
        try await h.runDrain()
        #expect(try h.local(id).syncStatus == "synced")
        // The server's trigger set display_updated_at to its own now.
        #expect(try h.serverRow(id).displayUpdatedAt != ServerTimestamp.isoString(milliseconds: try h.local(id).updatedAt))
        let before = try h.storeSnapshot()
        #expect(try h.store.applyRealtimeNote(try h.serverRow(id)) == .unchanged)
        #expect(try h.storeSnapshot() == before)
    }

    @Test func anotherDevicesEditWithinTwoSecondsOfALocalWriteIsStillApplied() async throws {
        let h = try await WriteHarness.make()
        let id = try h.createNote()
        try await h.runDrain()
        // The other device saves one second after this device's write. There is no
        // time-window echo filter.
        let soon = ServerTimestamp.isoString(milliseconds: LocalNoteDatabase.milliseconds(h.clock) + 1000)
        try h.otherDeviceWrites(id, html: "<p>Fake other words</p>", updatedAt: soon)
        #expect(try h.store.applyRealtimeNote(try h.serverRow(id)) == .applied)
        #expect(try h.decrypted(id).content == "<p>Fake other words</p>")
        #expect(try h.local(id).syncStatus == "synced")
        #expect(try h.queueSnapshot().isEmpty)
    }

    // MARK: Unsynced work

    @Test func anUpsertNeverAppliesOverAPendingNote() async throws {
        let h = try await WriteHarness.make()
        let id = try h.createNote()
        try await h.runDrain()
        try h.edit(id, html: "<p>Fake unsynced words</p>")
        try h.otherDeviceWrites(id)
        let before = try h.storeSnapshot()
        #expect(try h.store.applyRealtimeNote(try h.serverRow(id)) == .skippedLocalWork)
        #expect(try h.storeSnapshot() == before)
        #expect(try h.decrypted(id).content == "<p>Fake unsynced words</p>")
    }

    @Test func anUpsertNeverAppliesOverANoteInConflict() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict()
        try h.otherDeviceWrites(id, html: "<p>Fake third words</p>")
        let before = try h.storeSnapshot()
        #expect(try h.store.applyRealtimeNote(try h.serverRow(id)) == .skippedLocalWork)
        #expect(try h.storeSnapshot() == before)
    }

    @Test func anUpsertNeverAppliesOverANoteWithAQueuedWriteBlockedOrNot() async throws {
        for status in ["pending", "blocked"] {
            let h = try await WriteHarness.make()
            let id = try h.createNote()
            try await h.runDrain()
            let pin = try SyncKit.pin(h.store, noteId: id)
            try SyncKit.setEntry(h.store, pin, status: status)
            #expect(try h.local(id).syncStatus == "synced")
            try h.otherDeviceWrites(id)
            let before = try h.storeSnapshot()
            #expect(try h.store.applyRealtimeNote(try h.serverRow(id)) == .skippedLocalWork)
            #expect(try h.storeSnapshot() == before)
        }
    }

    @Test func anUpsertNeverAppliesOverANoteWithAKeptConflictVersion() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict()
        // A synced status with the record still kept, as a half-finished state would be.
        try h.setLocal(id, "syncStatus = 'synced'")
        try h.otherDeviceWrites(id)
        let before = try h.storeSnapshot()
        #expect(try h.store.applyRealtimeNote(try h.serverRow(id)) == .skippedLocalWork)
        #expect(try h.storeSnapshot() == before)
    }

    @Test func anOlderEventQueuedBehindAPullThatReadANewerVersionChangesNothing() async throws {
        let h = try await WriteHarness.make()
        let id = try h.createNote()
        try await h.runDrain()
        try h.otherDeviceWrites(id, html: "<p>Fake second words</p>")
        let older = try h.serverRow(id)
        try h.otherDeviceWrites(id, html: "<p>Fake third words</p>")
        try await h.pull()
        let before = try h.storeSnapshot()
        #expect(try h.store.applyRealtimeNote(older) == .stale)
        #expect(try h.storeSnapshot() == before)
        #expect(try h.decrypted(id).content == "<p>Fake third words</p>")
    }

    // MARK: Deletes

    @Test func aDeleteOverUnsyncedWorkKeepsTheWorkAsAConflict() async throws {
        let h = try await WriteHarness.make()
        let id = try h.createNote()
        try await h.runDrain()
        try h.edit(id, html: "<p>Fake unsynced words</p>")
        let queue = try h.queueSnapshot()
        h.fake.otherDeviceDeletes(id)
        #expect(try h.store.applyRealtimeNoteDelete(id: id, at: h.clock) == .conflictRecorded)
        #expect(try h.decrypted(id).content == "<p>Fake unsynced words</p>")
        #expect(try h.local(id).syncStatus == "conflict")
        #expect(try h.store.noteConflict(noteId: id)?.serverDeleted == true)
        #expect(try h.queueSnapshot() == queue)
    }

    @Test func aDeleteOfANoteWithOnlyAQueuedWriteKeepsItAsAConflict() async throws {
        let h = try await WriteHarness.make()
        let id = try h.createNote()
        try await h.runDrain()
        try SyncKit.pin(h.store, noteId: id)
        #expect(try h.store.applyRealtimeNoteDelete(id: id, at: h.clock) == .conflictRecorded)
        #expect(try h.store.note(id: LowercaseUUID(id)!) != nil)
    }

    @Test func aDeleteForANoteThisDeviceNeverHadChangesNothing() async throws {
        let h = try await WriteHarness.make()
        try h.createNote()
        let before = try h.storeSnapshot()
        #expect(try h.store.applyRealtimeNoteDelete(id: SyncKit.id(), at: h.clock) == .notHeld)
        #expect(try h.storeSnapshot() == before)
    }

    // MARK: Rows that are refused

    @Test func anotherUsersRowOrARowThatDoesNotSayWhoseItIsAppliesNothing() async throws {
        let h = try await WriteHarness.make()
        let id = h.serverNote()
        for owner in [Kit.otherUser.value, nil] {
            var row = try h.serverRow(id)
            row.userId = owner
            let before = try h.storeSnapshot()
            #expect(throws: RealtimeRefusal.anotherUsersRow(id: id)) { try h.store.applyRealtimeNote(row) }
            #expect(try h.storeSnapshot() == before)
        }
        let tag = h.serverTag()
        #expect(throws: RealtimeRefusal.anotherUsersRow(id: tag)) {
            try h.store.applyRealtimeTag(ServerTagVersion(id: tag, name: "Fake", color: "gold", createdAt: "2026-12-01T09:00:00Z"), owner: Kit.otherUser.value)
        }
        #expect(try h.storeSnapshot().isEmpty)
    }

    @Test func aPlaintextRowAppliesNothing() async throws {
        let h = try await WriteHarness.make()
        let id = h.serverNote()
        var titled = try h.serverRow(id)
        titled.title = "Fake plaintext title"
        var unencrypted = try h.serverRow(id)
        unencrypted.encryptedPayload = nil
        for row in [titled, unencrypted] {
            #expect(throws: RealtimeRefusal.plaintextServerNote(id: id)) { try h.store.applyRealtimeNote(row) }
        }
        #expect(try h.storeSnapshot().isEmpty)
    }

    @Test func aRowMissingAFieldAppliesNothing() async throws {
        let h = try await WriteHarness.make()
        let id = h.serverNote()
        var noUpdatedAt = try h.serverRow(id)
        noUpdatedAt.updatedAt = nil
        var noCreatedAt = try h.serverRow(id)
        noCreatedAt.createdAt = nil
        var badId = try h.serverRow(id)
        badId.id = id.uppercased()
        badId.userId = Kit.testUser.value
        for row in [noUpdatedAt, noCreatedAt, badId] {
            #expect(throws: RealtimeRefusal.malformedRow(id: row.id)) { try h.store.applyRealtimeNote(row) }
        }
        #expect(try h.storeSnapshot().isEmpty)
    }

    // MARK: Order against pulls and pushes

    @Test func aNoteThatArrivesByRealtimeDuringAPullIsAppliedAfterItAndTheScanDoesNotDeleteIt() async throws {
        let h = try await WriteHarness.make()
        let (engine, source, log) = try await h.realtimeEngine()
        // Hold the pull's last read, the link scan. The note id scan has already run.
        let held = h.fake.hold { $0.isPullRead && $0.table == "note_tags" }
        let pull = Task { try await engine.pullRemoteChanges() }
        await held.untilArrived()
        let id = h.serverNote()
        source.send(try h.upsertEvent(id))
        // Queued behind the pull, not applied inside it.
        try await Task.sleep(for: .milliseconds(50))
        #expect(try h.store.note(id: LowercaseUUID(id)!) == nil)
        #expect(log.outcomes.isEmpty)
        held.open()
        _ = try await pull.value
        await engine.settle()
        #expect(log.outcomes == [.applied(.applied)])
        #expect(try h.local(id).syncStatus == "synced")
    }

    @Test func anEventDuringAPushIsAppliedAfterIt() async throws {
        let h = try await WriteHarness.make()
        let (engine, source, log) = try await h.realtimeEngine()
        let local = try h.createNote()
        let held = h.fake.hold { $0.method == "POST" && $0.table == "notes" }
        let push = Task { try await engine.processQueue() }
        await held.untilArrived()
        let other = h.serverNote()
        source.send(try h.upsertEvent(other))
        try await Task.sleep(for: .milliseconds(50))
        #expect(log.outcomes.isEmpty)
        #expect(try h.store.note(id: LowercaseUUID(other)!) == nil)
        held.open()
        _ = try await push.value
        await engine.settle()
        #expect(log.outcomes == [.applied(.applied)])
        #expect(try h.local(local).syncStatus == "synced")
    }

    // MARK: Stops

    @Test func anEventAfterStopChangesNothingAndAQueuedOneIsDropped() async throws {
        let h = try await WriteHarness.make()
        let (engine, source, log) = try await h.realtimeEngine()
        // One event waits behind a held pull when the stop comes.
        let held = h.fake.hold { $0.isPullRead && $0.table == "notes" }
        let pull = Task { try await engine.pullRemoteChanges() }
        await held.untilArrived()
        let queued = h.serverNote()
        source.send(try h.upsertEvent(queued))
        engine.stop()
        held.open()
        _ = try? await pull.value
        await engine.settle()
        // And one arrives after the stop, as a message already in flight would.
        let late = h.serverNote()
        source.sendLate(try h.upsertEvent(late))
        source.sendLate(.noteDeleted(id: queued))
        await engine.settle()
        #expect(log.outcomes == [.stopped])
        #expect(try h.storeSnapshot().isEmpty)
        #expect(!source.isOpen)
        #expect(!engine.isRealtimeActive)
    }

    @MainActor
    @Test func anEventAfterALockOrSignOutChangesNothing() async throws {
        let h = try await WriteHarness.make()
        let (engine, source, log) = try await h.realtimeEngine()
        let holder = VaultKeyHolder()
        holder.hold(Kit.key(), for: Kit.testUser)
        let observation = engine.stopOnKeyClear(holder)
        holder.clear()
        source.sendLate(try h.upsertEvent(h.serverNote()))
        await engine.settle()
        #expect(log.outcomes.isEmpty)
        #expect(try h.storeSnapshot().isEmpty)
        #expect(!source.isOpen)
        observation.cancel()
    }

    /// With the editing switch read as off. Switch on: `RealAccountEditingTests`.
    @Test func switchOffEventsForAnAccountThatMayNotEditWriteNothing() async throws {
        let h = try await WriteHarness.make()
        let id = h.serverNote()
        let tag = h.serverTag()
        let directory = StoreTestKit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // A store for a user the test-account setting does not name.
        let store = try LocalNoteDatabase.openWithoutPermissionCheck(userId: Kit.otherUser, testAccount: Kit.testAccount.withSwitchOff, directory: directory)
        var row = try h.serverRow(id)
        row.userId = Kit.otherUser.value
        #expect(throws: LocalNoteDatabase.Failure.editingNotAllowed) { try store.applyRealtimeNote(row) }
        #expect(throws: LocalNoteDatabase.Failure.editingNotAllowed) { try store.applyRealtimeNoteDelete(id: id, at: h.clock) }
        #expect(throws: LocalNoteDatabase.Failure.editingNotAllowed) { try store.applyRealtimeTag(ServerTagVersion(id: tag, name: "Fake", color: "gold", createdAt: "2026-12-01T09:00:00Z"), owner: Kit.otherUser.value) }
        #expect(throws: LocalNoteDatabase.Failure.editingNotAllowed) { try store.applyRealtimeTagDelete(id: tag) }
        #expect(throws: LocalNoteDatabase.Failure.editingNotAllowed) { try store.applyRealtimeNoteLinks(noteId: id, links: [], at: h.clock) }
        #expect(try store.counts().notes == 0)
        #expect(try store.counts().queue == 0)
    }

    @Test func realtimeDoesNotStartForAnotherUsersSource() async throws {
        let h = try await WriteHarness.make()
        let engine = try h.engine()
        let source = FakeRealtimeSource(userId: Kit.otherUser)
        await #expect(throws: LocalNoteDatabase.Failure.transportForAnotherUser) {
            try await engine.startRealtime(source: source, links: try h.server())
        }
        #expect(source.subscribeCount == 0)
    }

    // MARK: The queue

    @Test func noRealtimeEventChangesTheQueueTable() async throws {
        let h = try await WriteHarness.make()
        // A store with queued work of every kind beside synced rows.
        let synced = try await h.syncedLocalNote()
        let pending = try await h.syncedLocalNote()
        try h.edit(pending, html: "<p>Fake unsynced words</p>")
        let tag = h.serverTag()
        try h.seedSyncedTag(tag)
        let queuedTag = try SyncKit.tagCreate(h.store)
        try SyncKit.addTag(h.store, noteId: pending, tagId: tag)
        h.serverLink(synced, tag)
        let fresh = h.serverNote()
        try h.otherDeviceWrites(synced)
        let queue = try h.queueSnapshot()
        #expect(!queue.isEmpty)

        let (engine, source, _) = try await h.realtimeEngine()
        for event in [
            try h.upsertEvent(fresh), try h.upsertEvent(synced), try h.upsertEvent(pending),
            .noteDeleted(id: pending), .noteDeleted(id: SyncKit.id()),
            try h.tagEvent(tag), .tagDeleted(id: queuedTag), .noteTagsChanged(noteId: synced),
            .noteTagsChanged(noteId: pending), .noteTagsChanged(noteId: SyncKit.id()),
        ] {
            source.send(event)
        }
        await engine.settle()
        #expect(try h.queueSnapshot() == queue)
    }

    @Test func aRowInAnUnknownFormatIsStoredLockedAndNeverQueued() async throws {
        let h = try await WriteHarness.make()
        let id = h.serverNote(encryptionVersion: 2)
        #expect(try h.store.applyRealtimeNote(try h.serverRow(id)) == .applied)
        let row = try h.local(id)
        let read = try NoteCipher.read(row.fields, noteId: LowercaseUUID(id)!, userId: Kit.testUser, keys: Kit.key())
        #expect(read == .locked)
        #expect(try h.queueSnapshot().isEmpty)
    }

    // MARK: Tags and links

    @Test func aTagWithLocalWorkIsLeftAloneByAnUpsertAndADelete() async throws {
        let h = try await WriteHarness.make()
        let tag = h.serverTag(name: "Fake server name")
        try h.seedSyncedTag(tag, name: "Fake local name", status: "pending")
        let before = try h.storeSnapshot()
        #expect(try h.store.applyRealtimeTag(ServerTagVersion(id: tag, name: "Fake server name", color: "gold", createdAt: "2026-12-01T09:00:00Z"), owner: Kit.testUser.value) == .skippedLocalWork)
        #expect(try h.store.applyRealtimeTagDelete(id: tag) == .skippedLocalWork)
        #expect(try h.storeSnapshot() == before)

        let queuedTag = try SyncKit.tagCreate(h.store)
        try h.seedSyncedTag(queuedTag)
        #expect(try h.store.applyRealtimeTagDelete(id: queuedTag) == .skippedLocalWork)
        #expect(try h.localTag(queuedTag) != nil)
    }

    @Test func aLinkEventForANoteThisDeviceDoesNotHoldSendsNothing() async throws {
        let h = try await WriteHarness.make()
        let (engine, source, log) = try await h.realtimeEngine()
        h.fake.clearLog()
        source.send(.noteTagsChanged(noteId: SyncKit.id()))
        await engine.settle()
        #expect(log.outcomes == [.applied(.notHeld)])
        #expect(h.fake.restRequests.isEmpty)
    }

    @Test func aLinkEventLeavesLinksWithLocalWorkAlone() async throws {
        let h = try await WriteHarness.make()
        let note = try await h.syncedLocalNote()
        let kept = h.serverTag(), added = h.serverTag(), removed = h.serverTag()
        for tag in [kept, added, removed] { try h.seedSyncedTag(tag) }
        // `kept` is linked here with a queued remove the server has not seen.
        h.serverLink(note, kept)
        try h.store.enqueue(.removeTag, entityType: .noteTag, entityId: "\(note):\(kept)", payload: #"{"noteId":"\#(note)","tagId":"\#(kept)"}"#, at: h.clock)
        // `added` is on the server with a queued add here too.
        h.serverLink(note, added)
        try SyncKit.addTag(h.store, noteId: note, tagId: added)
        // `removed` is linked here, pending, and not on the server yet.
        try h.seedLink(note, removed, status: "pending")
        let links = try h.localLinks()
        #expect(try h.store.applyRealtimeNoteLinks(noteId: note, links: [
            ServerNoteTagRow(noteId: note, tagId: kept), ServerNoteTagRow(noteId: note, tagId: added),
        ], at: h.clock) == .links(added: 0, removed: 0))
        #expect(try h.localLinks() == links)
    }
}
