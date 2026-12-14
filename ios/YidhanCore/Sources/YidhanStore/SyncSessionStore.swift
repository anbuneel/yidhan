import Foundation
import GRDB
import YidhanCore

/// What a save from the open editor did (168-5).
public enum EditorSaveOutcome: Equatable, Sendable {
    case saved
    /// Another device's version reached this note while the editor held words based on
    /// an older one. The words were saved, and that version was kept beside them as a
    /// conflict. Nothing was replaced.
    case conflictRecorded
}

/// The store's side of the app's sync wiring (milestone 168, session 5): the library
/// read from the local rows, the open editor's guarded save, and closing and deleting
/// the files at lock and sign-out.
extension LocalNoteDatabase {
    // MARK: The open editor's save

    /// Saves the open editor's words, as `apply` does, unless the row changed under them.
    ///
    /// `basedOn` is the content hash of the version the editor's words started from: the
    /// row it opened, or its own last save. When the row now holds another version that
    /// a pull or realtime stored (`synced`, another hash), saving would write words
    /// based on the old version over the new one, and the push would send them, because
    /// the row's server stamp is already the new one. So in the same transaction the
    /// new version is kept in `noteConflicts`, the words are saved, and the note reads
    /// `conflict`. The drain holds its writes until the reader chooses.
    ///
    /// `basedOn` nil (a new note) checks nothing.
    public func applyEditorSave(_ write: NoteWrite, basedOn expected: String?) throws -> EditorSaveOutcome {
        try checkWritable(write.userId)
        let now = Self.milliseconds(write.savedAt)
        return try queue.write { db in
            var outcome = EditorSaveOutcome.saved
            // The note was removed under the editor (another device deleted it while it
            // was synced here, so the realtime delete or the pull's scan dropped it).
            // The words are kept: the row comes back with them, as a delete conflict,
            // exactly as when the delete meets unsynced work (`applyRealtimeNoteDelete`).
            // The conflict screen then offers "Restore this note" or "Accept deletion".
            if expected != nil, !write.isNewNote,
               try String.fetchOne(db, sql: "SELECT id FROM notes WHERE id = ?", arguments: [write.noteId.value]) == nil {
                let encrypted = write.encrypted
                try db.execute(
                    sql: """
                    INSERT INTO notes (
                      id, userId, pinned, deletedAt, createdAt, updatedAt, syncStatus,
                      lastSyncedAt, serverUpdatedAt, localUpdatedAt,
                      encryptedPayload, encryptionIv, encryptionVersion, contentHash, confirmedContentHash
                    ) VALUES (?, ?, 0, NULL, ?, ?, 'conflict', NULL, NULL, ?, ?, ?, ?, ?, NULL)
                    """,
                    arguments: [
                        write.noteId.value, write.userId.value, now, now, now,
                        encrypted.ciphertext, encrypted.iv, encrypted.version, encrypted.contentHash,
                    ]
                )
                try Self.insertQueueEntry(
                    db, operation: "update", entityType: "note", entityId: write.noteId.value,
                    payload: Self.notePayload(encrypted, includePinned: false), at: now
                )
                try db.execute(
                    sql: "INSERT OR REPLACE INTO noteConflicts (noteId, serverDeleted, serverPinned, detectedAt) VALUES (?, 1, 0, ?)",
                    arguments: [write.noteId.value, now]
                )
                return .conflictRecorded
            }
            if let expected,
               let row = try Row.fetchOne(db, sql: "SELECT * FROM notes WHERE id = ?", arguments: [write.noteId.value]).map(StoredNoteRow.init(row:)),
               row.syncStatus == "synced", row.contentHash != expected {
                let raw = row.serverUpdatedAtRaw ?? ServerTimestamp.isoString(milliseconds: row.serverUpdatedAt ?? row.updatedAt)
                try db.execute(
                    sql: """
                    INSERT OR REPLACE INTO noteConflicts (
                      noteId, serverDeleted, serverUpdatedAtRaw, serverPinned, serverDeletedAt, serverDisplayUpdatedAt,
                      serverEncryptedPayload, serverEncryptionIv, serverEncryptionVersion, serverContentHash, detectedAt
                    ) VALUES (?, 0, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    arguments: [
                        row.id, raw, row.pinned, row.deletedAt.map { ServerTimestamp.isoString(milliseconds: $0) },
                        ServerTimestamp.isoString(milliseconds: row.updatedAt),
                        row.encryptedPayload, row.encryptionIv, row.encryptionVersion, row.contentHash, now,
                    ]
                )
                outcome = .conflictRecorded
            }
            try applyRow(db, write)
            if outcome == .conflictRecorded {
                try db.execute(sql: "UPDATE notes SET syncStatus = 'conflict' WHERE id = ?", arguments: [write.noteId.value])
            }
            return outcome
        }
    }

    /// Whether the server confirmed this note's current content: the row is `synced`
    /// and its content hash is the one the server returned (`getSaveLabel` on the web).
    public func isServerConfirmed(noteId: LowercaseUUID, contentHash: String?) throws -> Bool {
        guard let row = try note(id: noteId), let contentHash else { return false }
        return row.syncStatus == "synced" && row.contentHash == contentHash && row.confirmedContentHash == contentHash
    }

    // MARK: The library

    /// Why the local library could not be read.
    public enum LocalLibraryFailure: Error, Equatable, Sendable {
        /// A row broke the encryption invariant. Nothing is shown (fails closed).
        case unsafeRow
    }

    /// Every note not in the trash, decrypted in memory with `keys`, with its tags and
    /// where it stands with the server. A row whose ciphertext will not open is a locked
    /// note (`decryptionFailed`), never dropped. A note this device deleted or another
    /// device deleted is not here: the row is gone, or `deletedAt` is set. Reads only.
    public func localLibrary(keys: MasterKey, keysUserId: LowercaseUUID) throws -> [LibraryNote] {
        let (rows, conflicts, tags, links): ([StoredNoteRow], Set<String>, [String: LibraryTag], [(String, String)]) = try queue.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT * FROM notes WHERE deletedAt IS NULL").map(StoredNoteRow.init(row:))
            return (rows, try Self.conflictIds(db), try Self.tagsById(db), try Self.links(db))
        }
        let notes = try decryptForLibrary(rows, conflicts: conflicts, tags: tags, links: links, keys: keys, keysUserId: keysUserId)
        // `compareNotes` with the default sort: newest edit first, then by id.
        return notes.sorted { a, b in
            let left = a.updatedAt?.timeIntervalSince1970 ?? 0
            let right = b.updatedAt?.timeIntervalSince1970 ?? 0
            if left != right { return left > right }
            return a.id.value < b.id.value
        }
    }

    static func conflictIds(_ db: Database) throws -> Set<String> {
        Set(try String.fetchAll(db, sql: "SELECT noteId FROM noteConflicts"))
    }

    static func tagsById(_ db: Database) throws -> [String: LibraryTag] {
        var tags: [String: LibraryTag] = [:]
        for row in try Row.fetchAll(db, sql: "SELECT id, name, color FROM tags") {
            let id: String = row["id"]
            tags[id] = LibraryTag(id: id, name: row["name"], color: row["color"])
        }
        return tags
    }

    static func links(_ db: Database) throws -> [(String, String)] {
        try Row.fetchAll(db, sql: "SELECT noteId, tagId FROM noteTags").map { ($0["noteId"] as String, $0["tagId"] as String) }
    }

    /// Decrypts rows for the library or the trash, in the order given. A row for another
    /// user, a malformed id, keys for another user or a plaintext row fails the whole
    /// read (`unsafeRow`). A row whose ciphertext will not open is a locked note.
    func decryptForLibrary(
        _ rows: [StoredNoteRow],
        conflicts: Set<String>,
        tags: [String: LibraryTag],
        links: [(String, String)],
        keys: MasterKey,
        keysUserId: LowercaseUUID
    ) throws -> [LibraryNote] {
        var tagIdsByNote: [String: [String]] = [:]
        for (noteId, tagId) in links { tagIdsByNote[noteId, default: []].append(tagId) }

        var notes: [LibraryNote] = []
        notes.reserveCapacity(rows.count)
        for row in rows {
            guard let noteId = LowercaseUUID(row.id), row.userId == userId.value else { throw LocalLibraryFailure.unsafeRow }
            let read: ReadNote
            do {
                if keysUserId == userId {
                    read = try NoteCipher.read(row.fields, noteId: noteId, userId: userId, keys: keys)
                } else {
                    // Keys for another user open nothing here.
                    throw LocalLibraryFailure.unsafeRow
                }
            } catch let failure as LocalLibraryFailure {
                throw failure
            } catch {
                throw LocalLibraryFailure.unsafeRow
            }
            let opened = !read.decryptionFailed
            let state: LibraryNoteSyncState
            if row.syncStatus == "conflict" || conflicts.contains(row.id) {
                state = .conflict
            } else if row.syncStatus == "synced", row.confirmedContentHash == row.contentHash {
                state = .synced
            } else {
                state = .pending
            }
            let noteTags = (tagIdsByNote[row.id] ?? [])
                .compactMap { tags[$0] }
                .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
            notes.append(LibraryNote(
                id: noteId,
                title: opened ? read.title : "",
                content: opened ? read.content : "",
                decryptionFailed: !opened,
                pinned: row.pinned,
                createdAt: Date(timeIntervalSince1970: TimeInterval(row.createdAt) / 1000),
                updatedAt: Date(timeIntervalSince1970: TimeInterval(row.updatedAt) / 1000),
                tags: noteTags,
                preview: opened ? NotePreview.make(title: read.title, content: read.content) : nil,
                syncState: state
            ))
        }
        return notes
    }

    // MARK: Closing and deleting

    /// Closes the connection. Every later read or write throws; nothing reopens the file
    /// through this value. Waits for a transaction already running.
    public func close() throws {
        try queue.close()
    }

    /// Deletes every user's database under `directory` (the default directory when nil):
    /// the files and their folders. Sign-out runs this after closing the open store, as
    /// the web deletes its Dexie database (`clearOfflineData`).
    public static func deleteAllLocalData(directory: URL? = nil) throws {
        let root = try directory ?? defaultDirectory()
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        try FileManager.default.removeItem(at: root)
    }
}
