import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore

typealias Kit = StoreTestKit

@Suite("Local store: where it must not write")
struct LocalStoreShouldNotFireTests {
    // The editing switch is on. These first four run with it read as off
    // (`withSwitchOff`), so a flip back finds the store's own guard tested. The switch-on
    // cases are in `RealAccountEditingTests`.

    @Test func switchOffAUserWhoIsNotTheTestAccountCannotOpenAStore() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(throws: LocalNoteDatabase.Failure.editingNotAllowed) {
            try Kit.open(directory, user: Kit.otherUser, setting: Kit.testAccount.withSwitchOff)
        }
        // Refused before anything touched the disk.
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func switchOffWithNoTestAccountConfiguredNobodyCanOpenAStore() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        for user in [Kit.testUser, Kit.otherUser] {
            #expect(throws: LocalNoteDatabase.Failure.editingNotAllowed) {
                try Kit.open(directory, user: user, setting: TestAccountSetting.none.withSwitchOff)
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func switchOffTheStoreChecksPermissionOnEveryWriteNotOnlyOnOpen() throws {
        // A store that got opened for a user who may not edit (a UI bug, say) still
        // writes nothing.
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = Kit.key()
        for setting in [TestAccountSetting.none.withSwitchOff, Kit.testAccount.withSwitchOff] {
            let store = try LocalNoteDatabase.openWithoutPermissionCheck(userId: Kit.otherUser, testAccount: setting, directory: directory)
            let note = NoteForEditing.newNote(userId: Kit.otherUser)
            #expect(throws: LocalNoteDatabase.Failure.editingNotAllowed) {
                try store.apply(Kit.write("t", "<p>x</p>", for: note, key: key))
            }
            #expect(try store.counts() == (0, 0))
        }
    }

    @MainActor @Test func switchOffANonTestAccountsAutosaverWritesNothingOnAnyPath() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = Kit.key()
        let store = try LocalNoteDatabase.openWithoutPermissionCheck(userId: Kit.otherUser, testAccount: TestAccountSetting.none.withSwitchOff, directory: directory)
        // A new note, so the only thing between it and a row is the permission check.
        let note = NoteForEditing.newNote(userId: Kit.otherUser)
        let holder = VaultKeyHolder()
        holder.hold(key, for: Kit.otherUser)
        let session = EditorSession(note: note.note, storage: NSMutableAttributedString())
        let saver = NoteAutosaver(note: note, session: session, store: store, keys: { holder.heldKeys }, scheduler: NeverScheduler())
        let observation = holder.observeWillClear { saver.flush(.lock) }
        Kit.typeAtEnd("b", session)
        saver.editorDidChange()
        saver.flush(.debounce)
        saver.flush(.background)
        saver.retry()
        holder.clear()
        // The lock flush ran with the key live, and the store refused it.
        #expect(saver.state == .failed(.writeFailed))
        saver.close()
        // After the wipe, the close flush does not get as far as the store.
        #expect(saver.state == .failed(.locked))
        observation.cancel()
        #expect(saver.writeCount == 0)
        #expect(try store.counts() == (0, 0))
    }

    @Test func aWriteForAnotherUserIsRefused() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let note = NoteForEditing.newNote(userId: Kit.otherUser)
        #expect(throws: LocalNoteDatabase.Failure.wrongUser) {
            try store.apply(Kit.write("t", "<p>x</p>", for: note, key: Kit.key()))
        }
        #expect(try store.counts() == (0, 0))
    }

    @Test func anUpdateForANoteWithNoRowIsRefused() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        #expect(throws: LocalNoteDatabase.Failure.noteMissing) {
            try store.apply(Kit.write("t", "<p>x</p>", for: Kit.existing("<p>a</p>"), key: Kit.key()))
        }
        #expect(try store.counts() == (0, 0))
    }

    @Test func aFailureBetweenTheRowAndTheQueueLeavesNeither() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let key = Kit.key()
        store.betweenRowAndQueue = { _ in throw DatabaseError(resultCode: .SQLITE_FULL) }

        // A create: no row, no entry.
        let new = NoteForEditing.newNote(userId: Kit.testUser)
        #expect(throws: DatabaseError.self) { try store.apply(Kit.write("t", "<p>x</p>", for: new, key: key)) }
        #expect(try store.counts() == (0, 0))

        // An update: the row keeps its old ciphertext, no entry.
        store.betweenRowAndQueue = nil
        let existing = Kit.existing("<p>old</p>", title: "Old")
        try Kit.seed(existing, html: "<p>old</p>", in: store, key: key)
        let before = try #require(try store.note(id: existing.noteId))
        store.betweenRowAndQueue = { _ in throw DatabaseError(resultCode: .SQLITE_IOERR) }
        #expect(throws: DatabaseError.self) { try store.apply(Kit.write("New", "<p>new</p>", for: existing, key: key)) }
        #expect(try store.note(id: existing.noteId) == before)
        #expect(try store.counts() == (1, 0))
    }

    @MainActor @Test func aFailedWriteKeepsTheWordsAndARetryWritesOnce() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let key = Kit.key()
        let note = Kit.existing("<p>a</p>")
        try Kit.seed(note, html: "<p>a</p>", in: store, key: key)
        let session = EditorSession(note: note.note, storage: NSMutableAttributedString())
        let saver = NoteAutosaver(note: note, session: session, store: store, keys: { HeldKeys(keys: key, userId: Kit.testUser) }, scheduler: NeverScheduler())
        store.betweenRowAndQueue = { _ in throw DatabaseError(resultCode: .SQLITE_FULL) }
        Kit.typeAtEnd("b", session)
        #expect(!saver.flush(.debounce))
        #expect(saver.state == .failed(.writeFailed))
        #expect(saver.holdsUnsavedWords)
        #expect(NoteHTMLSerializer.serializeForSave(session.document) == "<p>ab</p>")
        #expect(try store.queueEntries().isEmpty)

        store.betweenRowAndQueue = nil
        #expect(saver.retry())
        #expect(saver.retry())
        #expect(saver.close())
        let entries = try store.queueEntries()
        #expect(entries.map(\.operation) == ["update"])
        let row = try #require(try store.note(id: note.noteId))
        #expect(try Kit.decrypt(row, key: key) == ("Fake title", "<p>ab</p>"))
    }

    @Test func aLockedNoteCannotReachTheStore() throws {
        // Ciphertext that does not open gives `.locked`, which holds no note to save with.
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let note = Kit.existing("<p>a</p>")
        try Kit.seed(note, html: "<p>a</p>", in: store, key: Kit.key())
        let row = try #require(try store.note(id: note.noteId))
        guard case .locked = try NoteForEditing.open(row.fields, noteId: note.noteId, userId: Kit.testUser, keys: Kit.key(99)) else {
            Issue.record("opened under another key")
            return
        }
        #expect(try store.queueEntries().isEmpty)
    }

    @Test func aReadOnlyNoteCannotReachTheStore() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let key = Kit.key()
        let id = LowercaseUUID(UUID())
        let sealed = try NoteCipher.encrypt(ValidatedNote(title: "t", content: "<ul data-type=\"taskList\"><li><p>x</p></li></ul>"), noteId: id, userId: Kit.testUser, keys: key)
        try store.insertSyncedNoteForDebug(noteId: id, encrypted: sealed, at: Kit.now)
        let row = try #require(try store.note(id: id))
        guard case .readOnly = try NoteForEditing.open(row.fields, noteId: id, userId: Kit.testUser, keys: key) else {
            Issue.record("a task list opened for editing")
            return
        }
        #expect(try store.queueEntries().isEmpty)
    }
}

@Suite("Local store: rows and queue")
struct LocalStoreWriteTests {
    @Test func aNewNoteInsertsAPendingRowAndQueuesACreate() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let key = Kit.key()
        let note = NoteForEditing.newNote(userId: Kit.testUser)
        let write = try Kit.write("Title", "<p>body</p>", for: note, key: key)
        try store.apply(write)

        let row = try #require(try store.note(id: note.noteId))
        let ms = Int64(Kit.now.timeIntervalSince1970 * 1000)
        #expect(row.userId == Kit.testUser.value)
        #expect(row.syncStatus == "pending")
        #expect(row.createdAt == ms && row.updatedAt == ms && row.localUpdatedAt == ms)
        #expect(row.lastSyncedAt == nil && row.serverUpdatedAt == nil && row.confirmedContentHash == nil)
        #expect(!row.pinned && row.deletedAt == nil)
        #expect(row.encryptedPayload == write.encrypted.ciphertext)
        #expect(row.encryptionIv == write.encrypted.iv)
        #expect(row.encryptionVersion == 1)
        #expect(row.contentHash == write.encrypted.contentHash)
        #expect(try Kit.decrypt(row, key: key) == ("Title", "<p>body</p>"))

        let entries = try store.queueEntries()
        #expect(entries.count == 1)
        let entry = entries[0]
        #expect(entry.operation == "create" && entry.entityType == "note" && entry.entityId == note.noteId.value)
        #expect(entry.status == "pending" && entry.retryCount == 0)
        #expect(entry.lastError == nil && entry.lastAttemptAt == nil && entry.blockedAt == nil)
        #expect(entry.createdAt == ms && entry.updatedAt == ms)
        #expect(LowercaseUUID(entry.clientMutationId)?.value == entry.clientMutationId)
        let payload = try #require(try JSONSerialization.jsonObject(with: Data(entry.payload.utf8)) as? [String: Any])
        #expect(Set(payload.keys) == ["title", "content", "pinned", "encrypted_payload", "encryption_iv", "encryption_version", "content_hash"])
        #expect(payload["title"] as? String == "" && payload["content"] as? String == "")
        #expect(payload["pinned"] as? Bool == false)
        #expect(payload["encrypted_payload"] as? String == write.encrypted.ciphertext)
        #expect(payload["encryption_iv"] as? String == write.encrypted.iv)
        #expect(payload["encryption_version"] as? Int == 1)
        #expect(payload["content_hash"] as? String == write.encrypted.contentHash)
    }

    @Test func anUpdateMovesSyncedToPendingAndKeepsWhatItDoesNotOwn() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let key = Kit.key()
        let note = Kit.existing("<p>a</p>")
        try Kit.seed(note, html: "<p>a</p>", in: store, key: key)
        let seeded = try #require(try store.note(id: note.noteId))

        let later = Kit.now.addingTimeInterval(60)
        try store.apply(Kit.write("Fake title", "<p>ab</p>", for: note, key: key, at: later))
        let row = try #require(try store.note(id: note.noteId))
        #expect(row.syncStatus == "pending")
        #expect(row.updatedAt == seeded.updatedAt + 60_000 && row.localUpdatedAt == row.updatedAt)
        #expect(row.createdAt == seeded.createdAt)
        #expect(row.lastSyncedAt == seeded.lastSyncedAt && row.serverUpdatedAt == seeded.serverUpdatedAt)
        #expect(row.confirmedContentHash == seeded.confirmedContentHash)
        #expect(row.contentHash != seeded.contentHash)
        let entries = try store.queueEntries()
        #expect(entries.map(\.operation) == ["update"])
        let payload = try #require(try JSONSerialization.jsonObject(with: Data(entries[0].payload.utf8)) as? [String: Any])
        // No pin on an update, as `updateEncryptedNote`.
        #expect(Set(payload.keys) == ["title", "content", "encrypted_payload", "encryption_iv", "encryption_version", "content_hash"])
    }

    @Test func twoQuickEditsLeaveOneUpdateAsTheWebCompacts() throws {
        // updateEncryptedNote deletes the note's earlier `update` entries before it adds
        // the new one (src/services/encryptedNotes.ts, "Compact: remove previous pending
        // updates to same note"). A queued create is kept. The web's filter does not
        // look at status, so a blocked update goes too (next test).
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let key = Kit.key()

        let existing = Kit.existing("<p>a</p>")
        try Kit.seed(existing, html: "<p>a</p>", in: store, key: key)
        try store.apply(Kit.write("Fake title", "<p>ab</p>", for: existing, key: key))
        try store.apply(Kit.write("Fake title", "<p>abc</p>", for: existing, key: key))
        #expect(try store.queueEntries().filter { $0.entityId == existing.noteId.value }.map(\.operation) == ["update"])

        let new = NoteForEditing.newNote(userId: Kit.testUser)
        try store.apply(Kit.write("", "<p>1</p>", for: new, key: key))
        try store.apply(Kit.write("", "<p>12</p>", for: new, key: key))
        try store.apply(Kit.write("", "<p>123</p>", for: new, key: key))
        let newEntries = try store.queueEntries().filter { $0.entityId == new.noteId.value }
        #expect(newEntries.map(\.operation) == ["create", "update"])

        // The latest update carries the latest text.
        let last = try #require(newEntries.last)
        let payload = try #require(try JSONSerialization.jsonObject(with: Data(last.payload.utf8)) as? [String: Any])
        let opened = try NoteCipher.decrypt(ciphertext: payload["encrypted_payload"] as! String, iv: payload["encryption_iv"] as! String, noteId: new.noteId, userId: Kit.testUser, keys: key)
        #expect(opened.content == "<p>123</p>")
    }

    @Test func aBlockedUpdateIsCompactedToo() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let key = Kit.key()
        let note = Kit.existing("<p>a</p>")
        try Kit.seed(note, html: "<p>a</p>", in: store, key: key)
        try store.apply(Kit.write("Fake title", "<p>ab</p>", for: note, key: key))
        let queue = try DatabaseQueue(path: store.databaseURL.path)
        try queue.write { try $0.execute(sql: "UPDATE syncQueue SET status = 'blocked', blockedAt = 1") }
        try store.apply(Kit.write("Fake title", "<p>abc</p>", for: note, key: key))
        let entries = try store.queueEntries()
        #expect(entries.map(\.operation) == ["update"])
        #expect(entries.map(\.status) == ["pending"])
    }

    @Test func eachUserHasTheirOwnFileAndTheFirstUsersQueueSurvives() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = Kit.key()

        // First user saves an edit.
        let first = try Kit.open(directory)
        try first.apply(Kit.write("", "<p>first user</p>", for: .newNote(userId: Kit.testUser), key: key))

        // Sign out, then in as another user. With the switch off that user may not
        // edit, so no store opens at all.
        #expect(throws: LocalNoteDatabase.Failure.editingNotAllowed) {
            try Kit.open(directory, user: Kit.otherUser, setting: Kit.testAccount.withSwitchOff)
        }
        // With the switch on, a real account that is not the test account opens its own
        // file, and it is empty: nothing of the first user.
        for setting in [Kit.testAccount, TestAccountSetting.none] {
            let second = try Kit.open(directory, user: Kit.otherUser, setting: setting)
            #expect(try second.counts() == (0, 0))
            #expect(try second.queueEntries().isEmpty)
            #expect(second.databaseURL != first.databaseURL)
            try second.close()
        }

        // The first user signs back in: the queued edit is still there.
        let again = try Kit.open(directory)
        #expect(try again.counts() == (1, 1))
        #expect(try again.queueEntries().map(\.operation) == ["create"])
    }
}

@Suite("Local store: schema and migrations")
struct LocalStoreSchemaTests {
    @Test func migratesAnEmptyFileAndOpensItAgain() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = Kit.key()
        do {
            let store = try Kit.open(directory)
            try store.apply(Kit.write("", "<p>x</p>", for: .newNote(userId: Kit.testUser), key: key))
        }
        let again = try Kit.open(directory)
        #expect(try again.counts() == (1, 1))
        let applied = try DatabaseQueue(path: again.databaseURL.path).read {
            try String.fetchAll($0, sql: "SELECT identifier FROM grdb_migrations")
        }
        #expect(applied == ["1-notes-and-sync-queue", "2-server-writes", "3-pull-cursors", "4-realtime-conflicts"])
    }

    @Test func aFileFromANewerBuildIsRefusedAndLeftAlone() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url: URL
        do {
            let store = try Kit.open(directory)
            try store.apply(Kit.write("", "<p>x</p>", for: .newNote(userId: Kit.testUser), key: Kit.key()))
            url = store.databaseURL
        }
        try DatabaseQueue(path: url.path).write {
            try $0.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('2-from-a-newer-build')")
        }
        let before = try Data(contentsOf: url)
        #expect(throws: LocalNoteDatabase.Failure.newerSchema) { try Kit.open(directory) }
        #expect(try Data(contentsOf: url) == before)
    }

    @Test func theNotesTableHasNoPlaintextColumn() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let columns = try DatabaseQueue(path: store.databaseURL.path).read { db in
            try db.columns(in: "notes").map(\.name)
        }
        #expect(columns == [
            "id", "userId", "pinned", "deletedAt", "createdAt", "updatedAt", "syncStatus",
            "lastSyncedAt", "serverUpdatedAt", "localUpdatedAt",
            "encryptedPayload", "encryptionIv", "encryptionVersion", "contentHash", "confirmedContentHash",
            // Migration 2 (168-2): a server timestamp, not note text.
            "serverUpdatedAtRaw",
        ])
        let queueColumns = try DatabaseQueue(path: store.databaseURL.path).read { db in
            try db.columns(in: "syncQueue").map(\.name)
        }
        #expect(queueColumns == [
            "id", "clientMutationId", "operation", "entityType", "entityId", "payload", "createdAt",
            "retryCount", "status", "lastError", "lastAttemptAt", "blockedAt", "updatedAt",
        ])
    }

    @Test func theSchemaRefusesPlaintextAndEmptyCiphertext() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let queue = try DatabaseQueue(path: store.databaseURL.path)
        let id = LowercaseUUID(UUID()).value
        let user = Kit.testUser.value
        // Empty ciphertext.
        #expect(throws: DatabaseError.self) {
            try queue.write { try $0.execute(sql: "INSERT INTO notes VALUES (?, ?, 0, NULL, 1, 1, 'pending', NULL, NULL, 1, '', 'iv', 1, 'h', NULL)", arguments: [id, user]) }
        }
        // An uppercase id.
        #expect(throws: DatabaseError.self) {
            try queue.write { try $0.execute(sql: "INSERT INTO notes VALUES (?, ?, 0, NULL, 1, 1, 'pending', NULL, NULL, 1, 'c', 'iv', 1, 'h', NULL)", arguments: [id.uppercased(), user]) }
        }
        // A queued note update that carries a plaintext title.
        #expect(throws: DatabaseError.self) {
            try queue.write {
                try $0.execute(
                    sql: "INSERT INTO syncQueue (clientMutationId, operation, entityType, entityId, payload, createdAt, updatedAt) VALUES ('m', 'update', 'note', ?, ?, 1, 1)",
                    arguments: [id, #"{"title":"plain","content":"","encrypted_payload":"c"}"#]
                )
            }
        }
        // A queued note create with no ciphertext.
        #expect(throws: DatabaseError.self) {
            try queue.write {
                try $0.execute(
                    sql: "INSERT INTO syncQueue (clientMutationId, operation, entityType, entityId, payload, createdAt, updatedAt) VALUES ('m', 'create', 'note', ?, ?, 1, 1)",
                    arguments: [id, #"{"title":"","content":""}"#]
                )
            }
        }
        #expect(try store.counts() == (0, 0))
    }

    @Test func theFilesAreExcludedFromBackup() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        for url in [store.databaseURL, store.databaseURL.deletingLastPathComponent(), directory] {
            let values = try url.resourceValues(forKeys: [.isExcludedFromBackupKey])
            #expect(values.isExcludedFromBackup == true, "\(url.lastPathComponent)")
        }
    }
}

@Suite("Local store: nothing decrypted on disk")
struct LocalStorePlaintextTests {
    @MainActor @Test func aKnownPhraseIsInNoFileAfterSavesLocksAndReopens() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = Kit.key()
        let phrase = "fake-canary-phrase-167-6"
        let titlePhrase = "fake-canary-title-167-6"
        let store = try Kit.open(directory)
        let note = Kit.existing("<p>start</p>", title: titlePhrase)
        try Kit.seed(note, html: "<p>start</p>", in: store, key: key)
        let holder = VaultKeyHolder()
        holder.hold(key, for: Kit.testUser)
        let session = EditorSession(note: note.note, storage: NSMutableAttributedString())
        let saver = NoteAutosaver(note: note, session: session, store: store, keys: { holder.heldKeys }, scheduler: NeverScheduler())
        let observation = holder.observeWillClear { saver.flush(.lock) }
        Kit.typeAtEnd(" \(phrase)", session)
        saver.flush(.debounce)
        Kit.typeAtEnd(" again \(phrase)", session)
        saver.flush(.background)
        Kit.typeAtEnd(" locked \(phrase)", session)
        holder.clear()
        observation.cancel()
        #expect(saver.writeCount == 3)
        // The saved text is really there, as ciphertext.
        let row = try #require(try store.note(id: note.noteId))
        #expect(try Kit.decrypt(row, key: Kit.key()).content.contains("locked \(phrase)"))

        let files = Kit.allFiles(under: directory)
        #expect(!files.isEmpty)
        for (url, data) in files {
            #expect(!Kit.contains(data, phrase), "\(url.lastPathComponent)")
            #expect(!Kit.contains(data, titlePhrase), "\(url.lastPathComponent)")
            #expect(!Kit.contains(data, "start"), "\(url.lastPathComponent)")
        }
    }
}
