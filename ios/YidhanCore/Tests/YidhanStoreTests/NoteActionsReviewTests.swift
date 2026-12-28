import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// 172-1, second review of PR 355. Each test fails without its fix. Every id, name and
// word here is made up.

@MainActor
@Suite("Pin, tags, trash: second review", .serialized)
struct NoteActionsReviewTests {
    /// Sends the queue one entry at a time, in queue order, until it is empty or `rounds`
    /// passes have run. The session stays offline, so only this drain sends.
    private func drainByHand(_ harness: HostHarness, rounds: Int = 8) async throws {
        let transport = try ServerSyncTransport(store: harness.store, server: try harness.write.server(), testAccount: Kit.testAccount)
        let drain = SyncDrain(store: harness.store, transport: transport, policy: .immediate, concurrencyLimit: 1)
        for _ in 0..<rounds where !harness.queue.filter({ $0.status == "pending" }).isEmpty {
            _ = try await drain.drain()
        }
    }

    // MARK: 1. The name-clash wait

    @Test func aRenameQueuedHereFreesTheNameAndTheNewTagKeepsIt() async throws {
        // Offline: rename "Fake work" to "Fake archive", make a new "Fake work", tag a
        // note with it. The create sorts before the rename and clashes on the name. It
        // must wait for the rename, not adopt the renamed tag.
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let noteId = LowercaseUUID(try await harness.syncedNote())!
        let actions = harness.actions()
        let old = try actions.createTag(named: "Fake work").get()
        await harness.session.settle()
        #expect(harness.fake.tagsById[old.id]?.name == "Fake work")

        await harness.goOffline()
        try actions.renameTag(old, to: "Fake archive").get()
        let new = try actions.createTag(named: "Fake work").get()
        #expect(actions.toggleTag(new.id, onNote: noteId))
        try await drainByHand(harness)

        #expect(harness.fake.tagsById[old.id]?.name == "Fake archive")
        #expect(harness.fake.tagsById[new.id]?.name == "Fake work")
        #expect(harness.fake.links.contains { $0.noteId == noteId.value && $0.tagId == new.id })
        #expect(!harness.fake.links.contains { $0.tagId == old.id })
        #expect(Set(try harness.store.tagList().map(\.name)) == ["Fake archive", "Fake work"])
        #expect(try harness.libraryNote(noteId.value).tags.map(\.name) == ["Fake work"])
        #expect(harness.queue.isEmpty)
    }

    @Test func aBlockedDeleteHereMakesTheCreateWaitAndARetryLandsBoth() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let noteId = LowercaseUUID(try await harness.syncedNote())!
        let actions = harness.actions()
        let old = try actions.createTag(named: "Fake work").get()
        await harness.session.settle()

        await harness.goOffline()
        #expect(actions.deleteTag(old))
        // The delete has run out of retries: it will not go by itself.
        try await harness.store.queue.write { db in
            try db.execute(sql: "UPDATE syncQueue SET status = 'blocked' WHERE entityType = 'tag' AND operation = 'delete'")
        }
        let new = try actions.createTag(named: "Fake work").get()
        #expect(actions.toggleTag(new.id, onNote: noteId))
        try await drainByHand(harness)

        // The create did not adopt the tag whose delete is blocked: it blocked too.
        #expect(harness.fake.tagsById[old.id]?.name == "Fake work")
        #expect(harness.fake.tagsById[new.id] == nil)
        #expect(!harness.fake.links.contains { $0.tagId == old.id })
        let create = try #require(harness.queue.first { $0.entityType == "tag" && $0.operation == "create" })
        #expect(create.status == "blocked")
        #expect(try harness.libraryNote(noteId.value).tags.map(\.id) == [new.id], "the tag and its link stay on this device")

        // "Retry blocked changes": the delete goes, then the create and the link land.
        try harness.store.retryBlockedEntries(at: Kit.now)
        try await drainByHand(harness)
        #expect(harness.fake.tagsById[old.id] == nil)
        #expect(harness.fake.tagsById[new.id]?.name == "Fake work")
        #expect(harness.fake.links.contains { $0.noteId == noteId.value && $0.tagId == new.id })
        #expect(harness.queue.isEmpty)
    }

    @Test func aClashWithATagThisDeviceHasNotTouchedIsStillAdopted() async throws {
        // Where it should not fire: another device made the name, and nothing here is
        // queued for that tag. The repair adopts it, as before.
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let noteId = LowercaseUUID(try await harness.syncedNote())!
        let actions = harness.actions()
        await harness.goOffline()
        let mine = try actions.createTag(named: "Fake shared").get()
        #expect(actions.toggleTag(mine.id, onNote: noteId))
        let theirs = SyncKit.id()
        let stamp = harness.fake.nextStamp()
        harness.fake.putTag(.init(userId: Kit.testUser.value, id: theirs, name: "Fake shared", color: "stone", createdAt: stamp, updatedAt: stamp))
        try await drainByHand(harness)
        #expect(harness.fake.links.contains { $0.noteId == noteId.value && $0.tagId == theirs })
        #expect(try harness.store.tagList().map(\.id) == [theirs])
        #expect(harness.queue.isEmpty)
    }

    // MARK: 2 and 9. Delete all

    @Test func deleteAllDeletesOnlyTheNotesTheReaderWasAskedAbout() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let asked = try await harness.syncedNote(title: "Fake asked")
        let later = try await harness.syncedNote(title: "Fake later")
        let actions = harness.actions(now: Date())
        #expect(actions.moveToTrash(try harness.libraryNote(asked)))
        actions.loadFaded()
        // "Delete all" tapped: the question names these.
        let shown = actions.deleteAllCandidates
        #expect(shown.map(\.value) == [asked])
        // While the question is open, another device trashes a second note; the view
        // follows the store.
        var row = try #require(harness.fake.note(later))
        row.deletedAt = harness.fake.nextStamp()
        row.updatedAt = harness.fake.nextStamp()
        harness.fake.put(row)
        await harness.session.syncAndWait()
        actions.storeChanged()
        #expect(try actions.loadedFaded().count == 2)

        #expect(actions.deleteAllFaded(shown) == 1)
        await harness.session.settle()
        #expect(harness.fake.note(asked) == nil)
        #expect(harness.fake.note(later) != nil, "a note the reader was not asked about stays")
        #expect(try harness.store.note(id: LowercaseUUID(later)!)?.deletedAt != nil)
    }

    @Test func deleteAllOffersNothingWhenEveryFadedNoteIsInConflict() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let id = try await harness.syncedNote()
        let actions = harness.actions(now: Date())
        #expect(actions.moveToTrash(try harness.libraryNote(id)))
        await harness.session.settle()
        try harness.putInConflict(id)
        actions.loadFaded()
        #expect(try actions.loadedFaded().count == 1)
        #expect(actions.deleteAllCandidates.isEmpty, "the button is disabled; no question for 0 notes")
        actions.dismissNotice()
        let mark = harness.writeRequests.count
        #expect(actions.deleteAllFaded(actions.deleteAllCandidates) == 0)
        await harness.session.settle()
        #expect(harness.writes(since: mark).isEmpty)
        #expect(actions.notice == nil)
    }

    // MARK: 3. Nothing decrypted outlives the key

    @Test(arguments: ["lock", "sign-out"])
    func trashedNotesTagsAndTheNoticeGoWhenTheKeyClears(path: String) async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let id = try await harness.syncedNote(title: "Fake secret title")
        let actions = NoteActions(session: harness.session, keys: { Kit.key() }, keyHolder: harness.holder, now: { Date() })
        _ = try actions.createTag(named: "Fake private").get()
        #expect(actions.moveToTrash(try harness.libraryNote(id)))
        actions.loadFaded()
        #expect(try actions.loadedFaded().first?.note.title == "Fake secret title")
        #expect(actions.notice != nil)

        // Auto-lock clears the key the way a lock does (`AppSession`); "lock" here
        // stands for both.
        if path == "sign-out" { harness.signOut() } else { harness.lock() }

        #expect(actions.isRetired)
        #expect(actions.faded == .idle)
        #expect(actions.tags.isEmpty)
        #expect(actions.notice == nil)
        // A view that asks again gets nothing back.
        actions.loadFaded()
        #expect(actions.faded == .idle)
        #expect(!actions.setPinned(noteId: LowercaseUUID(id)!, pinned: true))
    }

    // MARK: 4. The library's tags follow the store

    @Test func tagsRenamedOrDeletedOnAnotherDeviceShowWithoutAnAction() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let actions = harness.actions()
        // Read before the first sync, as the library does at unlock.
        #expect(actions.tags.isEmpty)
        let stamp = harness.fake.nextStamp()
        let kept = SyncKit.id(), gone = SyncKit.id()
        harness.fake.putTag(.init(userId: Kit.testUser.value, id: kept, name: "Fake before", color: "stone", createdAt: stamp, updatedAt: stamp))
        harness.fake.putTag(.init(userId: Kit.testUser.value, id: gone, name: "Fake gone", color: "stone", createdAt: stamp, updatedAt: stamp))
        await harness.session.syncAndWait()
        #expect(actions.tags.map(\.name) == ["Fake before", "Fake gone"])

        let later = harness.fake.nextStamp()
        harness.fake.putTag(.init(userId: Kit.testUser.value, id: kept, name: "Fake after", color: "stone", createdAt: stamp, updatedAt: later))
        harness.fake.otherDeviceDeletesTag(gone)
        await harness.session.syncAndWait()
        #expect(actions.tags.map(\.name) == ["Fake after"])
    }

    // MARK: 5. A screen kept open over a remote trash stays open

    @Test func aScreenWithUnsavedWordsOverARemoteTrashStaysOpenAfterItsNextSave() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let id = try await harness.syncedNote()
        let noteId = LowercaseUUID(id)!
        let registry = OpenNoteRegistry<FakeScreen>(session: harness.session, keyHolder: harness.holder, hooks: .init(
            flush: { screen, reason in screen.saver.flush(reason) },
            close: { $0.close() },
            holdsUnsavedWords: { $0.saver.holdsUnsavedWords }
        ))
        let screen = try harness.open(noteId, in: registry)
        Kit.typeAtEnd(" fake words being written", screen.editor)
        #expect(screen.saver.holdsUnsavedWords)

        var row = try #require(harness.fake.note(id))
        row.deletedAt = harness.fake.nextStamp()
        row.updatedAt = harness.fake.nextStamp()
        harness.fake.put(row)
        await harness.session.syncAndWait()
        #expect(registry.settleRemoved().isEmpty)
        #expect(registry.removedWhileOpen == [noteId])

        // The next autosave lands; the screen holds no unsaved words now. It must not
        // snap shut under the reader.
        #expect(screen.saver.flush(.debounce))
        #expect(!screen.saver.holdsUnsavedWords)
        await harness.session.settle()
        #expect(registry.settleRemoved().isEmpty)
        #expect(!screen.closed)

        // Restore from the screen's banner: the note is back, the mark goes.
        let actions = harness.actions()
        #expect(actions.restore(noteId: noteId))
        #expect(registry.settleRemoved().isEmpty)
        #expect(registry.removedWhileOpen.isEmpty)
        #expect(try harness.libraryNote(id).id == noteId)
    }

    // MARK: 6. A new note has nothing to pin, tag or delete until it is saved

    @Test func theNoteScreenOffersActionsOnlyOnceTheNoteHasARow() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let actions = harness.actions()
        let (saver, editor, _) = try harness.editor(nil)
        let noteId = saver.note.noteId
        #expect(!actions.offersActions(noteId: noteId), "an untouched new note offers nothing")
        Kit.typeAtEnd("Fake first words", editor)
        #expect(saver.flush(.debounce))
        #expect(actions.offersActions(noteId: noteId))
        #expect(actions.moveToTrash(noteId: noteId))
        #expect(!actions.offersActions(noteId: noteId), "a note in the trash offers nothing")
    }

    /// The tag line stands over the title. Its space is there before the first save, or
    /// the line would push the title and the body down while the reader types.
    @Test func aNewNoteKeepsTheSpaceOfTheTagLineUntilItsFirstSave() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let actions = harness.actions()
        let (saver, editor, _) = try harness.editor(nil)
        let noteId = saver.note.noteId
        #expect(actions.tagLine(noteId: noteId) == .emptySpace)
        Kit.typeAtEnd("Fake first words", editor)
        #expect(actions.tagLine(noteId: noteId) == .emptySpace, "typed, not saved")
        #expect(saver.flush(.debounce))
        #expect(actions.tagLine(noteId: noteId) == .shown)
        await harness.session.settle()
        #expect(actions.tagLine(noteId: noteId) == .shown)
    }

    // MARK: 7. A confirmed trash does not mark a note synced over a queued restore

    @Test func aConfirmedMetadataWriteLeavesTheNotePendingWhileANewerOneIsQueued() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let id = try await harness.syncedNote()
        let noteId = LowercaseUUID(id)!
        await harness.goOffline()
        let actions = harness.actions()
        #expect(actions.moveToTrash(noteId: noteId))
        let sent = try #require(harness.queue.first)
        // Undo while the trash is in flight: the restore replaces the queued entry.
        actions.undoTrash(noteId)
        let queued = try #require(harness.queue.first)
        #expect(queued.clientMutationId != sent.clientMutationId)

        // The trash's reply arrives.
        try harness.store.markNoteMetadataSynced(noteId: id, clientMutationId: sent.clientMutationId)
        #expect(try harness.localRow(id).syncStatus == "pending", "the restore has not gone")
        #expect(try harness.libraryNote(id).syncState == .pending)

        // Where it should fire: the restore's own reply, with nothing newer queued.
        try harness.store.markNoteMetadataSynced(noteId: id, clientMutationId: queued.clientMutationId)
        #expect(try harness.localRow(id).syncStatus == "synced")
    }
}
