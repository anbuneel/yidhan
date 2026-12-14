import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// Shared by the 172-1 tests: pin, tags, trash and delete through `NoteActions`, the real
// session, store, transport and `SupabaseNoteWriteServer`, against `FakeWriteServer`. No
// socket, no real server. Every id, title, tag name and word here is made up.

@MainActor
extension HostHarness {
    /// The actions for the open session, with the test clock.
    func actions(now: Date = Kit.now) -> NoteActions {
        NoteActions(session: session, keys: { Kit.key() }, now: { now })
    }

    /// The library as the app reads it.
    func libraryNotes() throws -> [LibraryNote] {
        try store.localLibrary(keys: Kit.key(), keysUserId: Kit.testUser)
    }

    func libraryNote(_ id: String) throws -> LibraryNote {
        try #require(try libraryNotes().first { $0.id.value == id })
    }

    /// A note another device saved, pulled here and synced.
    func syncedNote(title: String = "Fake title") async throws -> String {
        let id = try serverNote(title: title)
        await session.syncAndWait()
        return id
    }

    /// Requests that changed something on the server, as `METHOD table`.
    func writes(since mark: Int = 0) -> [String] {
        Array(writeRequests.dropFirst(mark)).map { "\($0.method) \($0.table)" }
    }

    /// Puts a note into conflict as a delete conflict does (168-4), straight into the
    /// store.
    func putInConflict(_ noteId: String) throws {
        try store.queue.write { db in
            try db.execute(sql: "UPDATE notes SET syncStatus = 'conflict' WHERE id = ?", arguments: [noteId])
            try db.execute(
                sql: "INSERT OR REPLACE INTO noteConflicts (noteId, serverDeleted, serverPinned, detectedAt) VALUES (?, 1, 0, ?)",
                arguments: [noteId, LocalNoteDatabase.milliseconds(Kit.now)]
            )
        }
    }

    /// Moves a note's `deletedAt` straight in the store, as a pull of an old trash would.
    func setDeletedAt(_ noteId: String, _ date: Date?) throws {
        try store.queue.write { db in
            try db.execute(sql: "UPDATE notes SET deletedAt = ? WHERE id = ?", arguments: [date.map(LocalNoteDatabase.milliseconds), noteId])
        }
    }

    var queue: [QueueEntryRow] { store.queueEntriesOrEmpty }

    func localRow(_ noteId: String) throws -> StoredNoteRow {
        try #require(try store.note(id: LowercaseUUID(noteId)!))
    }

    /// The network watch says offline, and the session has heard it.
    func goOffline() async {
        reachability.report(false)
        await until { session.isOffline }
    }
}

extension NoteActions {
    /// The faded view's notes; throws when it did not load, so a test cannot pass
    /// without asserting.
    func loadedFaded() throws -> [FadedNote] {
        guard case .loaded(let notes) = faded else { throw FadedNotLoaded(state: faded) }
        return notes
    }

    struct FadedNotLoaded: Error { let state: FadedState }
}

extension NoteActions.TagActionError: CustomStringConvertible {
    public var description: String { message }
}

