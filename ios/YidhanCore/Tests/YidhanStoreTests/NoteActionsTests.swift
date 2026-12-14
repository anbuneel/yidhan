import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// 172-1: pin, tags, trash and delete, where they should fire. Each change reaches the
// server once and survives a pull.

@MainActor
@Suite("Pin, tags, trash", .serialized)
struct NoteActionsTests {
    /// A full sync, then the local row and the server row.
    private func pullAndRead(_ harness: HostHarness, _ id: String) async throws -> (local: StoredNoteRow?, server: FakeWriteServer.NoteRow?) {
        await harness.session.syncAndWait()
        await harness.session.settle()
        return (try harness.store.note(id: LowercaseUUID(id)!), harness.fake.note(id))
    }

    @Test func pinAndUnpinReachTheServerOnceEachAndSurviveAPull() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let id = try await harness.syncedNote()
        let actions = harness.actions()
        let mark = harness.writeRequests.count

        #expect(actions.setPinned(try harness.libraryNote(id), true))
        #expect(try harness.libraryNote(id).pinned, "shown pinned at once, before any send")
        await harness.session.settle()
        var (local, server) = try await pullAndRead(harness, id)
        #expect(server?.pinned == true)
        #expect(local?.pinned == true && local?.syncStatus == "synced")

        #expect(actions.setPinned(noteId: LowercaseUUID(id)!, pinned: false))
        await harness.session.settle()
        (local, server) = try await pullAndRead(harness, id)
        #expect(server?.pinned == false && local?.pinned == false)
        #expect(harness.writes(since: mark) == ["PATCH notes", "PATCH notes"])
        let bodies = harness.writeRequests.dropFirst(mark).compactMap { $0.bodyObject?.keys.sorted() }
        #expect(bodies == [["pinned"], ["pinned"]], "a pin writes the one column")
    }

    @Test func trashRestoreAndPermanentDeleteReachTheServerOnceEach() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let id = try await harness.syncedNote()
        let actions = harness.actions(now: Date())
        let mark = harness.writeRequests.count

        #expect(actions.moveToTrash(try harness.libraryNote(id)))
        #expect(actions.notice?.text == NoteActionCopy.movedToFaded)
        #expect(actions.notice?.undo?.value == id)
        #expect(try harness.libraryNotes().isEmpty, "gone from the library at once")
        await harness.session.settle()
        var (local, server) = try await pullAndRead(harness, id)
        #expect(server?.deletedAt != nil && local?.deletedAt != nil)
        #expect(try harness.libraryNotes().isEmpty, "a pull does not bring it back")

        actions.loadFaded()
        guard case .loaded(let faded) = actions.faded, let note = faded.first else {
            Issue.record("not in the faded view")
            return
        }
        #expect(note.note.title == "Fake title", "decrypted for the faded view")
        #expect(actions.restore(note))
        if case .loaded(let after) = actions.faded { #expect(after.isEmpty, "the faded view follows") }
        await harness.session.settle()
        (local, server) = try await pullAndRead(harness, id)
        #expect(server?.deletedAt == nil && local?.deletedAt == nil)
        #expect(try harness.libraryNotes().map(\.id.value) == [id])

        #expect(actions.moveToTrash(noteId: LowercaseUUID(id)!))
        await harness.session.settle()
        actions.loadFaded()
        guard case .loaded(let again) = actions.faded, let trashed = again.first else { return }
        #expect(actions.deletePermanently(trashed))
        await harness.session.settle()
        (local, server) = try await pullAndRead(harness, id)
        #expect(local == nil && server == nil)
        #expect(harness.writes(since: mark) == ["PATCH notes", "PATCH notes", "PATCH notes", "DELETE notes"])
        #expect(harness.queue.isEmpty)
    }

    @Test func undoPutsTheNoteBack() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let id = try await harness.syncedNote()
        let actions = harness.actions(now: Date())
        #expect(actions.moveToTrash(try harness.libraryNote(id)))
        let undo = try #require(actions.notice?.undo)
        actions.undoTrash(undo)
        #expect(actions.notice?.text == NoteActionCopy.restored)
        #expect(try harness.libraryNotes().map(\.id.value) == [id])
        // Trash and restore were compacted into one entry before anything was sent.
        #expect(harness.queue.map(\.operation) == ["restore"])
        await harness.session.settle()
        #expect(harness.fake.note(id)?.deletedAt == nil)
    }

    @Test func eachChangeAsksForOnePushAndOneReloadAndWaitsForNoNetwork() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let id = try await harness.syncedNote()
        let actions = harness.actions(now: Date())
        // The server holds every write: a change must not wait for it.
        let held = harness.fake.hold { $0.method != "GET" }
        let reloads = harness.localChanges
        let pushes = harness.session.pushRuns

        #expect(actions.setPinned(try harness.libraryNote(id), true))
        #expect(harness.localChanges == reloads + 1)
        await held.untilArrived()
        #expect(harness.session.pushRuns == pushes + 1)
        // While that push is held, three more changes: each reloads once and asks once;
        // the asks wait for the running push and then run as one.
        guard case .success(let tag) = actions.createTag(named: "Fake held") else { return }
        #expect(actions.toggleTag(tag.id, onNote: LowercaseUUID(id)!))
        #expect(actions.moveToTrash(noteId: LowercaseUUID(id)!))
        #expect(harness.localChanges == reloads + 4)
        held.open()
        await harness.session.settle()
        #expect(harness.session.pushRuns == pushes + 2)
        #expect(harness.queue.isEmpty)
    }

    // MARK: Tags

    @Test func aTagMadeOfflineWithALinkSyncsInOrderAndSurvivesAPull() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let id = try await harness.syncedNote()
        await harness.goOffline()
        let actions = harness.actions()
        guard case .success(let tag) = actions.createTag(named: "  Fake journal ") else { return }
        #expect(tag.name == "Fake journal")
        #expect(tag.color == TagDefaults.color)
        #expect(actions.tags.map(\.name) == ["Fake journal"])
        #expect(actions.toggleTag(tag.id, onNote: LowercaseUUID(id)!))
        #expect(try harness.libraryNote(id).tags.map(\.name) == ["Fake journal"])

        harness.reachability.report(true)
        await harness.until { harness.session.isSyncing }
        await harness.session.settle()
        #expect(harness.writes() == ["POST tags", "POST note_tags"])
        #expect(harness.fake.tagsById[tag.id]?.name == "Fake journal")
        #expect(harness.fake.tagsById[tag.id]?.color == "stone")
        await harness.session.syncAndWait()
        #expect(try harness.libraryNote(id).tags.map(\.id) == [tag.id])
    }

    @Test func removingATagFromANoteRemovesTheLinkOnTheServer() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let id = try await harness.syncedNote()
        let noteId = LowercaseUUID(id)!
        let actions = harness.actions()
        guard case .success(let tag) = actions.createTag(named: "Fake") else { return }
        #expect(actions.toggleTag(tag.id, onNote: noteId))
        await harness.session.settle()
        #expect(harness.fake.links.count == 1)
        #expect(actions.tags(ofNote: noteId).map(\.id) == [tag.id])

        #expect(actions.toggleTag(tag.id, onNote: noteId))
        #expect(actions.tags(ofNote: noteId).isEmpty)
        await harness.session.settle()
        #expect(harness.fake.links.isEmpty)
        await harness.session.syncAndWait()
        #expect(try harness.libraryNote(id).tags.isEmpty)
    }

    @Test func renameKeepsTheColourAndDeleteTakesTheLinksHereAndOnTheServer() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let id = try await harness.syncedNote()
        let noteId = LowercaseUUID(id)!
        // A tag another device made, with a colour from before colours left the UI.
        let stamp = harness.fake.nextStamp()
        let tagId = SyncKit.id()
        harness.fake.putTag(.init(userId: Kit.testUser.value, id: tagId, name: "Fake old", color: "plum", createdAt: stamp, updatedAt: stamp))
        await harness.session.syncAndWait()
        let actions = harness.actions()
        let tag = try #require(actions.tags.first)
        #expect(tag.color == "plum")

        if case .failure(let error) = actions.renameTag(tag, to: "Fake NEW") { Issue.record("\(error)") }
        // A case change of its own name is not a duplicate.
        if case .failure(let error) = actions.renameTag(try #require(actions.tags.first), to: "Fake new") { Issue.record("\(error)") }
        #expect(actions.toggleTag(tagId, onNote: noteId))
        await harness.session.settle()
        #expect(harness.fake.tagsById[tagId]?.name == "Fake new")
        #expect(harness.fake.tagsById[tagId]?.color == "plum", "the colour stays")
        #expect(harness.writes().filter { $0 == "PATCH tags" }.count == 1, "the two renames were compacted into one")

        #expect(actions.deleteTag(try #require(actions.tags.first)))
        #expect(actions.tags.isEmpty)
        #expect(try harness.libraryNote(id).tags.isEmpty, "its links go here at once")
        await harness.session.settle()
        #expect(harness.fake.tagsById[tagId] == nil)
        #expect(harness.fake.links.isEmpty)
        await harness.session.syncAndWait()
        #expect(try harness.store.tagList().isEmpty)
    }

    // MARK: The open note

    @Test func aTrashMadeHereSavesAndClosesTheOpenScreenFirst() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let id = try await harness.syncedNote()
        let registry = harness.registry()
        let screen = try harness.open(LowercaseUUID(id)!, in: registry)
        Kit.typeAtEnd(" and last words", screen.editor)
        let actions = harness.actions(now: Date())
        actions.closeOpenNote = { registry.closeBeforeLocalChange($0) }

        #expect(actions.moveToTrash(noteId: LowercaseUUID(id)!))
        #expect(screen.closed)
        #expect(registry.count == 0)
        let row = try harness.localRow(id)
        #expect(row.deletedAt != nil)
        #expect(try Kit.decrypt(row, key: Kit.key()).content == "<p>Fake server words and last words</p>", "the words were saved first")
        // No later save from the old screen brings it back as a conflict.
        await harness.session.settle()
        #expect(try harness.localRow(id).syncStatus != "conflict")
        #expect(harness.fake.note(id)?.deletedAt != nil)
    }

    @Test func aTrashWaitsWhenTheOpenScreenCouldNotSave() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let id = try await harness.syncedNote()
        let registry = OpenNoteRegistry<FakeScreen>(session: harness.session, keyHolder: harness.holder, hooks: .init(
            flush: { _, _ in false },
            close: { $0.close() },
            holdsUnsavedWords: { _ in true }
        ))
        let screen = try harness.open(LowercaseUUID(id)!, in: registry)
        let actions = harness.actions()
        actions.closeOpenNote = { registry.closeBeforeLocalChange($0) }

        #expect(!actions.moveToTrash(noteId: LowercaseUUID(id)!))
        #expect(!screen.closed)
        #expect(try harness.localRow(id).deletedAt == nil)
        #expect(harness.queue.isEmpty)
    }

    @Test func aNoteTrashedOnAnotherDeviceClosesAnIdleScreenAndKeepsOneWithUnsavedWords() async throws {
        // The web leaves an open note removed elsewhere unless it holds an unsaved draft
        // (`onOpenNoteRemoved` in `App.tsx`).
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let idle = try await harness.syncedNote(title: "Fake idle")
        let busy = try await harness.syncedNote(title: "Fake busy")
        let unsaved = Set([busy])
        let registry = OpenNoteRegistry<FakeScreen>(session: harness.session, keyHolder: harness.holder, hooks: .init(
            flush: { screen, reason in screen.saver.flush(reason) },
            close: { $0.close() },
            holdsUnsavedWords: { unsaved.contains($0.saver.note.noteId.value) }
        ))
        let idleScreen = try harness.open(LowercaseUUID(idle)!, in: registry)
        let busyScreen = try harness.open(LowercaseUUID(busy)!, in: registry)
        // Another device trashes both; a pull brings it here.
        for id in [idle, busy] {
            var row = try #require(harness.fake.note(id))
            row.deletedAt = harness.fake.nextStamp()
            row.updatedAt = harness.fake.nextStamp()
            harness.fake.put(row)
        }
        await harness.session.syncAndWait()
        #expect(try harness.localRow(idle).deletedAt != nil)

        let closed = registry.settleRemoved()
        #expect(closed.map(\.value) == [idle])
        #expect(idleScreen.closed)
        #expect(!busyScreen.closed)
        // Pinned on another device: the screen stays.
        #expect(registry.settleRemoved().isEmpty)
    }

    @Test func aPinFromAnotherDeviceLeavesTheOpenScreenOpen() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let id = try await harness.syncedNote()
        let registry = OpenNoteRegistry<FakeScreen>(session: harness.session, keyHolder: harness.holder, hooks: .init(
            flush: { screen, reason in screen.saver.flush(reason) },
            close: { $0.close() },
            holdsUnsavedWords: { _ in false }
        ))
        let screen = try harness.open(LowercaseUUID(id)!, in: registry)
        harness.fake.otherDevicePins(id)
        await harness.session.syncAndWait()
        #expect(try harness.localRow(id).pinned)
        #expect(registry.settleRemoved().isEmpty)
        #expect(!screen.closed)
    }

    @Test func aNewNoteNotYetSavedIsNotTakenForADeletedOne() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let registry = OpenNoteRegistry<FakeScreen>(session: harness.session, keyHolder: harness.holder, hooks: .init(
            flush: { screen, reason in screen.saver.flush(reason) },
            close: { $0.close() },
            holdsUnsavedWords: { _ in false }
        ))
        let screen = try harness.open(nil, in: registry)
        #expect(registry.settleRemoved().isEmpty)
        #expect(!screen.closed)
    }

    // MARK: The library's filter and search

    @Test func theTagFilterAndSearchNeverShowATrashedNote() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let kept = try await harness.syncedNote(title: "Fake sundial kept")
        let trashed = try await harness.syncedNote(title: "Fake sundial trashed")
        let actions = harness.actions(now: Date())
        guard case .success(let tag) = actions.createTag(named: "Fake journal") else { return }
        #expect(actions.toggleTag(tag.id, onNote: LowercaseUUID(kept)!))
        #expect(actions.toggleTag(tag.id, onNote: LowercaseUUID(trashed)!))
        #expect(actions.moveToTrash(try harness.libraryNote(trashed)))

        let library = Library()
        library.finishLoad(library.beginLoad(), with: .success(try harness.libraryNotes()))
        library.toggleTagFilter(tag.id)
        #expect(library.visibleNotes.map(\.id.value) == [kept])
        library.search.setQuery("sundial")
        await library.search.waitUntilSettled()
        #expect(library.search.outcome.notes?.map(\.id.value) == [kept])
        // Export reads the whole library, never the filter, and never the trash.
        #expect(library.notes.map(\.id.value) == [kept])
    }
}

@MainActor
@Suite("Pin, tags, trash: observation", .serialized)
struct NoteActionsObservationTests {
    @Test func aViewReadingANotesTagsIsToldWhenALinkChanges() async throws {
        // The tag picker reads `tags(ofNote:)`. A link change leaves `tags` equal, so
        // without the change count the picker's checkmark did not move (review, PR 355).
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let noteId = LowercaseUUID(try await harness.syncedNote())!
        let actions = harness.actions()
        guard case .success(let tag) = actions.createTag(named: "Fake") else { return }
        let told = Told()
        withObservationTracking {
            _ = actions.tags(ofNote: noteId)
        } onChange: {
            told.value = true
        }
        #expect(actions.toggleTag(tag.id, onNote: noteId))
        #expect(told.value)
    }

    private final class Told: @unchecked Sendable { var value = false }
}
