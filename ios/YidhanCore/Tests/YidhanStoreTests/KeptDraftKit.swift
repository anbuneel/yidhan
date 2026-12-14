import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore

// Shared by the issue 353 tests (kept drafts). Every id, title and word here is made up.

enum DraftKit {
    /// Words the tests look for in every byte on disk. Never real note text.
    static let canaryTitle = "Fake canary title 353"
    static let canaryBody = "Fake canary body 353"
    /// A title over the 200-character limit: the save fails with `titleTooLong`.
    static let longTitle = canaryTitle + String(repeating: " fake", count: 40)

    enum FakeWriteError: Error { case refused }
}

/// How the tests make a save fail.
enum SaveFailure: String, CaseIterable, Sendable {
    /// A title over the limit, typed in the last moments.
    case titleTooLong
    /// SQLite refuses the write (a trigger raises).
    case sqliteError
    /// The server says the database is behind: no write is allowed.
    case databaseBehind
}

@MainActor
extension HostHarness {
    /// A registry wired as `SyncedNotes` wires it.
    func draftRegistry(drafts: KeptDrafts? = nil) -> OpenNoteRegistry<FakeScreen> {
        OpenNoteRegistry(session: session, keyHolder: holder, hooks: .init(
            flush: { screen, reason in screen.saver.flush(reason) },
            close: { screen in screen.close() },
            holdsUnsavedWords: { $0.saver.holdsUnsavedWords },
            unsavedWords: { $0.saver.unsavedWords }
        ), drafts: drafts)
    }

    /// The test user's drafts folder.
    var draftFolder: URL {
        directory.appendingPathComponent(Kit.testUser.value, isDirectory: true).appendingPathComponent("drafts", isDirectory: true)
    }

    /// The draft files, by name.
    func draftFiles() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: draftFolder.path)) ?? []).sorted()
    }

    /// The test user's drafts, read as a later run would, with the test key.
    func readDrafts(key: MasterKey = Kit.key()) -> [KeptDrafts.Entry] {
        KeptDrafts(userDirectory: draftFolder.deletingLastPathComponent(), userId: Kit.testUser, mayWrite: true).entries(keys: key)
    }

    /// Opens a never-saved note's screen under a kept draft's id.
    func openKeptNew(_ noteId: LowercaseUUID, in registry: OpenNoteRegistry<FakeScreen>) throws -> FakeScreen {
        let opened = try #require(session.openKeptNewNote(noteId))
        guard case .editable(let note) = opened.opening else { throw OpenFailure.notEditable }
        let editorSession = EditorSession(note: note.note, storage: NSMutableAttributedString())
        let saver = NoteAutosaver(note: note, session: editorSession, store: opened.store, keys: { [holder] in holder.heldKeys }, scheduler: NeverScheduler())
        let screen = FakeScreen(saver: saver, editor: editorSession)
        registry.add(noteId, model: screen, store: opened.store)
        return screen
    }

    /// Makes the next save of `screen` fail in the given way. The words typed stay.
    func makeSaveFail(_ failure: SaveFailure, _ screen: FakeScreen) throws {
        switch failure {
        case .titleTooLong:
            screen.saver.title = DraftKit.longTitle
        case .sqliteError:
            try store.queue.write { db in
                try db.execute(sql: "CREATE TRIGGER fakeRefuseUpdate BEFORE UPDATE ON notes BEGIN SELECT RAISE(ABORT, 'fake refusal'); END")
                try db.execute(sql: "CREATE TRIGGER fakeRefuseInsert BEFORE INSERT ON notes BEGIN SELECT RAISE(ABORT, 'fake refusal'); END")
            }
        case .databaseBehind:
            host.schemaGate.update(.databaseBehind(appliedVersion: 0, requiredVersion: 1))
        }
    }

    /// Undoes `makeSaveFail`, between a lock and the next unlock, so a restore can save.
    func clearSaveFailure(_ failure: SaveFailure) throws {
        switch failure {
        case .titleTooLong:
            break
        case .sqliteError:
            let store = try Kit.open(directory)
            try store.queue.write { db in
                try db.execute(sql: "DROP TRIGGER IF EXISTS fakeRefuseUpdate")
                try db.execute(sql: "DROP TRIGGER IF EXISTS fakeRefuseInsert")
            }
            try store.close()
        case .databaseBehind:
            host.schemaGate.update(.ok(appliedVersion: 1))
        }
    }

    /// Restores a draft into a screen the way the app does: the body as unsaved words,
    /// then the title.
    @discardableResult
    func restore(_ noteId: LowercaseUUID, slot: String? = nil, in registry: OpenNoteRegistry<FakeScreen>) -> KeptDraftOffers.RestoreRefusal? {
        registry.restoreDraft(noteId, slot: slot) { screen, draft, note in
            screen.editor.loadUnsaved(note)
            screen.saver.title = draft.title
            return true
        }
    }

    /// The stored row's decrypted title and body.
    func stored(_ noteId: LowercaseUUID) throws -> (title: String, content: String)? {
        guard let row = try store.note(id: noteId) else { return nil }
        return try Kit.decrypt(row, key: Kit.key())
    }
}
