import Foundation
import GRDB
import YidhanCore

/// Why a conflict resolve did not finish. In every case the conflict is still open.
public enum ConflictResolveError: Error, Equatable, Sendable {
    /// No conflict is kept for this note: it was resolved already, or never existed.
    case noConflict
    /// The kept conflict changed while the choice was made (another event replaced it).
    /// Open the screen again.
    case conflictChanged
    /// The choice needs a version that did not open here (`NoteConflictPreview.allows`).
    case versionLocked
    /// The key is wiped or belongs to another user.
    case locked
    /// The copy could not be made (a body over the cap).
    case copyRefused(NoteSaveError)
    /// A stop (lock, auto-lock, sign-out) came first. Nothing was written.
    case stopped
}

/// What a resolve did.
public struct ConflictResolution: Equatable, Sendable {
    public let noteId: String
    public let choice: NoteConflictChoice
    /// The copy of the unchosen version, if the choice makes one.
    public let copyId: String?
    /// False when the copy was already there from an earlier attempt.
    public let copyCreated: Bool
}

/// Conflict previews and resolution, the store side (milestone 168, session 4).
///
/// Web reference: `resolveConflict` in `src/hooks/useSyncEngine.ts`, which runs under the
/// sync lock. Here the engine runs it on its one queue (`SyncEngine.resolveConflict`).
///
/// A resolve is two transactions, in this order:
/// 1. The copy of the unchosen version, as a new `pending` note with its queued create.
///    Its id comes from the note and the copied ciphertext (`NoteConflictCopy.copyId`),
///    so a second attempt finds it and makes no second copy.
/// 2. The choice: the queue and the note row changed for it, and the conflict record
///    deleted. The pull cursor is never touched, so the next pull reads the note again.
///
/// A crash between the two leaves the copy and the open conflict; nothing is lost and a
/// second resolve does not duplicate the copy. iOS differs from the web in one way: the
/// web also writes the chosen version to the server directly, then marks it synced; iOS
/// only queues, and the next drain sends it, so a resolve sends no request of its own.
extension LocalNoteDatabase {
    /// Every kept conflict, oldest first.
    public func noteConflicts() throws -> [StoredNoteConflict] {
        try queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM noteConflicts ORDER BY detectedAt, noteId").map(StoredNoteConflict.init(row:))
        }
    }

    /// Both versions of a note in conflict, decrypted in memory. Nil when no conflict is
    /// kept for the note. A plaintext version throws, as every read does.
    public func conflictPreview(noteId: LowercaseUUID, keys: MasterKey, keysUserId: LowercaseUUID) throws -> NoteConflictPreview? {
        // A wiped key would show this device's own version as unreadable.
        guard keysUserId == userId, !keys.isWiped else { throw ConflictResolveError.locked }
        guard let (local, conflict) = try conflictState(noteId.value) else { return nil }
        return try Self.preview(local: local, conflict: conflict, userId: userId, keys: keys)
    }

    /// Resolves a conflict. See the type comment for the order of the two steps.
    ///
    /// - `.local`: this device's version is queued as an update over the kept server
    ///   version, which becomes the version this device last saw, so the push does not
    ///   conflict again unless the server moved since. The server version is the copy.
    ///   Queued note creates and updates are replaced; a queued pin or trash stays.
    /// - `.server`: the kept server version is stored as `synced` and every queued note
    ///   write is dropped, as on the web. This device's version is the copy.
    /// - `.both`: as `.server`; the copy is this device's version, titled `(copy)`.
    /// - On a delete conflict, `.local` queues the note to be created again, with its
    ///   links; `.server` accepts the deletion and removes the note here, its links and
    ///   every queued write for them, with no copy, as on the web; `.both` keeps a copy
    ///   of this device's version and then accepts the deletion.
    ///
    /// `expected` is the token of the preview the reader chose from
    /// (`NoteConflictPreview.token`). When the stored conflict or the local note no
    /// longer matches it, nothing is written and the resolve throws `conflictChanged`:
    /// show the screen again with a fresh preview.
    @discardableResult
    public func resolveNoteConflict(
        noteId: LowercaseUUID,
        choice: NoteConflictChoice,
        expected: NoteConflictToken,
        keys: MasterKey,
        keysUserId: LowercaseUUID,
        at date: Date
    ) throws -> ConflictResolution {
        try checkWritable(userId)
        guard keysUserId == userId, !keys.isWiped else { throw ConflictResolveError.locked }
        guard let (local, conflict) = try conflictState(noteId.value) else { throw ConflictResolveError.noConflict }
        guard Self.token(local: local, conflict: conflict) == expected else { throw ConflictResolveError.conflictChanged }
        let preview = try Self.preview(local: local, conflict: conflict, userId: userId, keys: keys)
        guard preview.allows(choice) else { throw ConflictResolveError.versionLocked }

        // Step 1: the copy, before either original changes.
        var copyId: String?
        var copyCreated = false
        if let source = Self.copySource(preview: preview, choice: choice, local: local, conflict: conflict) {
            let id = NoteConflictCopy.copyId(sourceNoteId: noteId, copiedCiphertext: source.ciphertext)
            let write: NoteWrite
            do {
                write = try NoteConflictCopy.prepare(
                    title: source.title, content: source.content, suffix: source.suffix,
                    copyId: id, userId: userId, keys: keys, keysUserId: keysUserId, now: date
                )
            } catch .locked {
                throw ConflictResolveError.locked
            } catch {
                throw ConflictResolveError.copyRefused(error)
            }
            copyCreated = try saveConflictCopy(write)
            copyId = id.value
        }
        try afterSavingConflictCopy?()

        // Step 2: the choice, then the record goes.
        try checkWritable(userId)
        let now = Self.milliseconds(date)
        try queue.write { db in
            guard let current = try Row.fetchOne(db, sql: "SELECT * FROM noteConflicts WHERE noteId = ?", arguments: [noteId.value]).map(StoredNoteConflict.init(row:)) else {
                throw ConflictResolveError.noConflict
            }
            let row = try Row.fetchOne(db, sql: "SELECT * FROM notes WHERE id = ?", arguments: [noteId.value]).map(StoredNoteRow.init(row:))
            guard current == conflict, row == local else { throw ConflictResolveError.conflictChanged }
            switch (choice, conflict.serverDeleted) {
            case (.local, false):
                try Self.keepLocalVersion(db, local: local, conflict: conflict, at: now)
            case (.server, false), (.both, false):
                try Self.keepServerVersion(db, local: local, conflict: conflict)
            case (.local, true):
                try Self.restoreDeletedNote(db, local: local, at: now)
            case (.server, true), (.both, true):
                try Self.acceptDeletion(db, noteId: local.id)
            }
            try db.execute(sql: "DELETE FROM noteConflicts WHERE noteId = ?", arguments: [noteId.value])
        }
        return ConflictResolution(noteId: noteId.value, choice: choice, copyId: copyId, copyCreated: copyCreated)
    }

    // MARK: Steps

    /// The copy as a new `pending` note and its queued create, unless a note with its
    /// id is already here: then nothing is written, and the copy there, edited or not,
    /// is kept. Returns whether it wrote.
    func saveConflictCopy(_ write: NoteWrite) throws -> Bool {
        try checkWritable(write.userId)
        let now = Self.milliseconds(write.savedAt)
        let encrypted = write.encrypted
        return try queue.write { db in
            if try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM notes WHERE id = ?", arguments: [write.noteId.value]) ?? 0 > 0 {
                return false
            }
            try db.execute(
                sql: """
                INSERT INTO notes (
                  id, userId, pinned, deletedAt, createdAt, updatedAt, syncStatus,
                  lastSyncedAt, serverUpdatedAt, localUpdatedAt,
                  encryptedPayload, encryptionIv, encryptionVersion, contentHash, confirmedContentHash
                ) VALUES (?, ?, 0, NULL, ?, ?, 'pending', NULL, NULL, ?, ?, ?, ?, ?, NULL)
                """,
                arguments: [
                    write.noteId.value, write.userId.value, now, now, now,
                    encrypted.ciphertext, encrypted.iv, encrypted.version, encrypted.contentHash,
                ]
            )
            try Self.insertQueueEntry(
                db, operation: "create", entityType: "note", entityId: write.noteId.value,
                payload: Self.notePayload(encrypted, includePinned: true), at: now
            )
            return true
        }
    }

    /// `.local` on a content conflict.
    private static func keepLocalVersion(_ db: Database, local: StoredNoteRow, conflict: StoredNoteConflict, at now: Int64) throws {
        guard let raw = conflict.serverUpdatedAtRaw, let stamp = ServerStamp(raw), let serverHash = conflict.serverContentHash else {
            throw ConflictResolveError.conflictChanged
        }
        try db.execute(
            sql: "DELETE FROM syncQueue WHERE entityType = 'note' AND entityId = ? AND operation IN ('create', 'update')",
            arguments: [local.id]
        )
        // The kept server version becomes the one this device last saw. The update then
        // passes its conflict check unless the server moved again since, and filters on
        // the raw string the read before it returns.
        try db.execute(
            sql: """
            UPDATE notes SET syncStatus = 'pending', lastSyncedAt = ?, serverUpdatedAt = ?, serverUpdatedAtRaw = ?, confirmedContentHash = ?
            WHERE id = ?
            """,
            arguments: [stamp.milliseconds, stamp.milliseconds, stamp.raw, serverHash, local.id]
        )
        try insertQueueEntry(db, operation: "update", entityType: "note", entityId: local.id, payload: chosenPayload(local, deletedAt: local.deletedAt), at: now)
    }

    /// `.server` and `.both` on a content conflict: the kept snapshot, stored as a pull
    /// would store it.
    private static func keepServerVersion(_ db: Database, local: StoredNoteRow, conflict: StoredNoteConflict) throws {
        guard let raw = conflict.serverUpdatedAtRaw, let stamp = ServerStamp(raw),
              let payload = conflict.serverEncryptedPayload, let iv = conflict.serverEncryptionIv,
              let version = conflict.serverEncryptionVersion, let hash = conflict.serverContentHash,
              let display = ServerTimestamp.milliseconds(conflict.serverDisplayUpdatedAt ?? raw)
        else { throw ConflictResolveError.conflictChanged }
        var deletedAt: Int64?
        if let text = conflict.serverDeletedAt {
            guard let ms = ServerTimestamp.milliseconds(text) else { throw ConflictResolveError.conflictChanged }
            deletedAt = ms
        }
        try db.execute(sql: "DELETE FROM syncQueue WHERE entityType = 'note' AND entityId = ?", arguments: [local.id])
        let note = PulledNote(
            id: local.id, pinned: conflict.serverPinned, deletedAt: deletedAt, createdAt: local.createdAt,
            displayUpdatedAt: display, stamp: stamp,
            encryptedPayload: payload, encryptionIv: iv, encryptionVersion: version, contentHash: hash
        )
        try storeServerNote(db, note, userId: local.userId)
    }

    /// `.local` on a delete conflict: queue the note to be created again, with its links.
    private static func restoreDeletedNote(_ db: Database, local: StoredNoteRow, at now: Int64) throws {
        try db.execute(
            sql: "DELETE FROM syncQueue WHERE (entityType = 'note' AND entityId = ?) OR (entityType = 'noteTag' AND entityId LIKE ?)",
            arguments: [local.id, "\(local.id):%"]
        )
        try insertQueueEntry(db, operation: "create", entityType: "note", entityId: local.id, payload: chosenPayload(local, deletedAt: nil), at: now)
        let tagIds = try String.fetchAll(db, sql: "SELECT tagId FROM noteTags WHERE noteId = ? ORDER BY tagId", arguments: [local.id])
        for tagId in tagIds {
            try db.execute(
                sql: "UPDATE noteTags SET syncStatus = 'pending', lastSyncedAt = NULL WHERE noteId = ? AND tagId = ?",
                arguments: [local.id, tagId]
            )
            try queueLink(db, .addTag, noteId: local.id, tagId: tagId, at: now)
        }
        try db.execute(sql: "UPDATE notes SET syncStatus = 'pending', deletedAt = NULL WHERE id = ?", arguments: [local.id])
    }

    /// `.server` on a delete conflict (`deleteOriginalNoteLocalState`).
    private static func acceptDeletion(_ db: Database, noteId: String) throws {
        try db.execute(
            sql: "DELETE FROM syncQueue WHERE (entityType = 'note' AND entityId = ?) OR (entityType = 'noteTag' AND entityId LIKE ?)",
            arguments: [noteId, "\(noteId):%"]
        )
        try db.execute(sql: "DELETE FROM noteTags WHERE noteId = ?", arguments: [noteId])
        try db.execute(sql: "DELETE FROM notes WHERE id = ?", arguments: [noteId])
    }

    // MARK: Reading

    private func conflictState(_ noteId: String) throws -> (StoredNoteRow, StoredNoteConflict)? {
        try queue.read { db in
            guard let conflict = try Row.fetchOne(db, sql: "SELECT * FROM noteConflicts WHERE noteId = ?", arguments: [noteId]).map(StoredNoteConflict.init(row:)),
                  let local = try Row.fetchOne(db, sql: "SELECT * FROM notes WHERE id = ?", arguments: [noteId]).map(StoredNoteRow.init(row:))
            else { return nil }
            return (local, conflict)
        }
    }

    private static func preview(local: StoredNoteRow, conflict: StoredNoteConflict, userId: LowercaseUUID, keys: MasterKey) throws -> NoteConflictPreview {
        guard let noteId = LowercaseUUID(local.id) else { throw ConflictResolveError.conflictChanged }
        var server: StoredNoteFields?
        var serverAt: Int64?
        if !conflict.serverDeleted {
            server = StoredNoteFields(
                title: "", content: "",
                encryptedPayload: conflict.serverEncryptedPayload, encryptionIv: conflict.serverEncryptionIv,
                encryptionVersion: conflict.serverEncryptionVersion, contentHash: conflict.serverContentHash
            )
            serverAt = conflict.serverUpdatedAtRaw.flatMap(ServerTimestamp.milliseconds)
        }
        return try NoteConflictPreview.open(
            noteId: noteId, userId: userId, local: local.fields, server: server,
            localEditedAt: local.localUpdatedAt, serverUpdatedAt: serverAt, keys: keys
        ).showing(token(local: local, conflict: conflict))
    }

    static func token(local: StoredNoteRow, conflict: StoredNoteConflict) -> NoteConflictToken {
        NoteConflictToken(
            serverDeleted: conflict.serverDeleted,
            serverUpdatedAtRaw: conflict.serverUpdatedAtRaw,
            serverContentHash: conflict.serverContentHash,
            localContentHash: local.contentHash,
            localUpdatedAt: local.localUpdatedAt,
            localSyncStatus: local.syncStatus
        )
    }

    /// The token of the conflict stored now, for tests.
    func currentConflictToken(_ noteId: String) throws -> NoteConflictToken? {
        try conflictState(noteId).map { Self.token(local: $0.0, conflict: $0.1) }
    }

    /// The version to copy, its ciphertext (for the copy's id) and the copy's suffix.
    private static func copySource(
        preview: NoteConflictPreview,
        choice: NoteConflictChoice,
        local: StoredNoteRow,
        conflict: StoredNoteConflict
    ) -> (title: String, content: String, ciphertext: String, suffix: String)? {
        switch (choice, conflict.serverDeleted) {
        case (.local, false):
            guard case .opened(let title, let content) = preview.server, let ciphertext = conflict.serverEncryptedPayload else { return nil }
            return (title, content, ciphertext, NoteConflictCopy.conflictCopySuffix)
        case (.server, false):
            guard case .opened(let title, let content) = preview.local else { return nil }
            return (title, content, local.encryptedPayload, NoteConflictCopy.conflictCopySuffix)
        case (.both, _):
            guard case .opened(let title, let content) = preview.local else { return nil }
            return (title, content, local.encryptedPayload, NoteConflictCopy.keepBothSuffix)
        case (.local, true), (.server, true):
            return nil
        }
    }

    /// The queued payload for this device's chosen version: empty plaintext columns, the
    /// four encryption fields, its pin, and whether it is faded, as the web's
    /// `notePayload`. `deletedAt` is always sent: without it the server keeps the other
    /// version's, and a note another device faded would stay in Faded notes.
    private static func chosenPayload(_ local: StoredNoteRow, deletedAt: Int64?) -> String {
        let object: [String: Any] = [
            "title": "",
            "content": "",
            "pinned": local.pinned,
            "encrypted_payload": local.encryptedPayload,
            "encryption_iv": local.encryptionIv,
            "encryption_version": local.encryptionVersion,
            "content_hash": local.contentHash,
            "deleted_at": deletedAt.map { ServerTimestamp.isoString(milliseconds: $0) as Any } ?? NSNull(),
        ]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}
