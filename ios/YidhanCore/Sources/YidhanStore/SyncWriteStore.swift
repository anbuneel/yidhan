import Foundation
import GRDB
import YidhanCore

/// The note metadata a zero-row update may find another device changed
/// (`NOTE_METADATA_FIELDS` in `syncEngine.ts`).
public enum NoteMetadataField: String, CaseIterable, Sendable {
    case pinned
    case deletedAt = "deleted_at"
    case displayUpdatedAt = "display_updated_at"
}

/// The server version a write or a realtime delete found in conflict. Ciphertext only.
///
/// A delete conflict (168-4) has `serverDeleted` set and no server fields: the other
/// device deleted the note while this device had unsynced work in it. Every other row
/// has all of them (the table's checks hold both rules).
public struct StoredNoteConflict: Equatable, Sendable {
    public let noteId: String
    public let serverDeleted: Bool
    public let serverUpdatedAtRaw: String?
    public let serverPinned: Bool
    public let serverDeletedAt: String?
    public let serverDisplayUpdatedAt: String?
    public let serverEncryptedPayload: String?
    public let serverEncryptionIv: String?
    public let serverEncryptionVersion: Int?
    public let serverContentHash: String?
    public let detectedAt: Int64

    init(row: Row) {
        noteId = row["noteId"]
        serverDeleted = row["serverDeleted"]
        serverUpdatedAtRaw = row["serverUpdatedAtRaw"]
        serverPinned = row["serverPinned"]
        serverDeletedAt = row["serverDeletedAt"]
        serverDisplayUpdatedAt = row["serverDisplayUpdatedAt"]
        serverEncryptedPayload = row["serverEncryptedPayload"]
        serverEncryptionIv = row["serverEncryptionIv"]
        serverEncryptionVersion = row["serverEncryptionVersion"]
        serverContentHash = row["serverContentHash"]
        detectedAt = row["detectedAt"]
    }
}

/// A local tag row (`LocalTag` in `offlineDb.ts`).
struct StoredTagRow: Equatable, Sendable {
    let id: String
    let name: String
    let color: String
    let syncStatus: String
    let lastSyncedAt: Int64?

    init(row: Row) {
        id = row["id"]
        name = row["name"]
        color = row["color"]
        syncStatus = row["syncStatus"]
        lastSyncedAt = row["lastSyncedAt"]
    }
}

/// A local note-tag link (`LocalNoteTag` in `offlineDb.ts`).
struct StoredNoteTagRow: Equatable, Sendable {
    let noteId: String
    let tagId: String
    let syncStatus: String
    let lastSyncedAt: Int64?

    init(row: Row) {
        noteId = row["noteId"]
        tagId = row["tagId"]
        syncStatus = row["syncStatus"]
        lastSyncedAt = row["lastSyncedAt"]
    }
}

/// The local writes the server writes lead to (milestone 168, session 2).
///
/// Web reference: `markNoteSynced` and `clearQueuedNoteCreates` in `offlineNotes.ts`,
/// `markTagSynced` in `offlineTags.ts`, and `raiseNoteConflict`, `adoptServerMetadata`,
/// `requeueNoteTagLinks` and `settleRebuiltNote` in `syncEngine.ts`.
///
/// Each runs `checkWritable` first and is one transaction, so a lock or a crash leaves
/// either all of it or none of it.
extension LocalNoteDatabase {
    // MARK: Notes

    /// `markNoteSynced`: after a server-confirmed write. `confirmedHash` is the hash the
    /// server's row holds; pass `.none` (outer nil) to keep the stored one, as the web's
    /// `undefined` does. The note reads `synced` only when that hash is its own; an edit
    /// made while the write was in flight leaves it `pending`.
    func markNoteSynced(noteId: String, stamp: ServerStamp, confirmedHash: String??) throws {
        try checkWritable(userId)
        try queue.write { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT contentHash, confirmedContentHash FROM notes WHERE id = ?", arguments: [noteId]) else { return }
            let contentHash: String = row["contentHash"]
            let stored: String? = row["confirmedContentHash"]
            let confirmed: String? = confirmedHash ?? stored
            try db.execute(
                sql: """
                UPDATE notes SET
                  syncStatus = ?, confirmedContentHash = ?, lastSyncedAt = ?, serverUpdatedAt = ?, serverUpdatedAtRaw = ?
                WHERE id = ?
                """,
                arguments: [
                    confirmed == contentHash ? "synced" : "pending", confirmed,
                    stamp.milliseconds, stamp.milliseconds, stamp.raw, noteId,
                ]
            )
        }
    }

    /// Re-queues the note's tag links before a rebuild's insert is sent, so a reply lost
    /// after the insert landed does not lose them: the server's cascade deleted them,
    /// and the next drain finds the row and never rebuilds again. A link the server
    /// already has answers `23505`, which is done.
    func requeueNoteTagLinks(noteId: String, at date: Date) throws {
        try checkWritable(userId)
        let now = Self.milliseconds(date)
        try queue.write { db in
            try Self.requeueLinks(db, noteId: noteId, at: now)
        }
    }

    @discardableResult
    private static func requeueLinks(_ db: Database, noteId: String, at now: Int64) throws -> Int {
        let tagIds = try String.fetchAll(db, sql: "SELECT tagId FROM noteTags WHERE noteId = ? ORDER BY tagId", arguments: [noteId])
        for tagId in tagIds {
            try db.execute(
                sql: "UPDATE noteTags SET syncStatus = 'pending', lastSyncedAt = NULL WHERE noteId = ? AND tagId = ?",
                arguments: [noteId, tagId]
            )
            try queueLink(db, .addTag, noteId: noteId, tagId: tagId, at: now)
        }
        return tagIds.count
    }

    /// A pin, trash or restore the server confirmed. The reply has no content hash, so
    /// the server version this device last saw (`lastSyncedAt`, `serverUpdatedAt`,
    /// `serverUpdatedAtRaw`) is left alone, and a conflict stays a conflict. A newer
    /// write for the note still queued (a restore after the trash being confirmed)
    /// leaves it pending, as `adoptServerMetadata` does (172-1).
    func markNoteMetadataSynced(noteId: String, clientMutationId: String) throws {
        try checkWritable(userId)
        try queue.write { db in
            let newer = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM syncQueue WHERE entityType = 'note' AND entityId = ? AND clientMutationId <> ?",
                arguments: [noteId, clientMutationId]
            ) ?? 0
            guard newer == 0 else { return }
            try db.execute(
                sql: """
                UPDATE notes SET syncStatus = CASE
                  WHEN syncStatus = 'conflict' THEN 'conflict'
                  WHEN confirmedContentHash IS NOT NULL AND confirmedContentHash = contentHash THEN 'synced'
                  ELSE 'pending' END
                WHERE id = ?
                """,
                arguments: [noteId]
            )
        }
    }

    /// The update path's "no actual conflict": the server moved but holds this device's
    /// words, so its version becomes the one this device last saw.
    func noteServerVersionSeen(noteId: String, stamp: ServerStamp) throws {
        try checkWritable(userId)
        try queue.write { db in
            try db.execute(
                sql: "UPDATE notes SET lastSyncedAt = ?, serverUpdatedAt = ?, serverUpdatedAtRaw = ? WHERE id = ?",
                arguments: [stamp.milliseconds, stamp.milliseconds, stamp.raw, noteId]
            )
        }
    }

    /// `raiseNoteConflict`: marks the local note `conflict` and keeps the server's
    /// version beside it. Neither copy changes. The server row must be encrypted; the
    /// caller has checked.
    func recordNoteConflict(noteId: String, server: ServerNoteRow, at date: Date) throws {
        try checkWritable(userId)
        guard server.isLaunchEncrypted, let updatedAt = server.updatedAt else { throw Failure.invalidEntry }
        let now = Self.milliseconds(date)
        try queue.write { db in
            try db.execute(sql: "UPDATE notes SET syncStatus = 'conflict' WHERE id = ?", arguments: [noteId])
            try db.execute(
                sql: """
                INSERT OR REPLACE INTO noteConflicts (
                  noteId, serverUpdatedAtRaw, serverPinned, serverDeletedAt, serverDisplayUpdatedAt,
                  serverEncryptedPayload, serverEncryptionIv, serverEncryptionVersion, serverContentHash, detectedAt
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    noteId, updatedAt, server.pinned ?? false, server.deletedAt, server.displayUpdatedAt,
                    server.encryptedPayload, server.encryptionIv, server.encryptionVersion, server.contentHash, now,
                ]
            )
        }
    }

    /// `updateStoredConflict`: a pin, trash or restore of a note in conflict went out, so
    /// the server's row is newer than the one kept. Keeps the newest, words included:
    /// another device may have written since. Does nothing when the conflict has ended,
    /// when another device deleted the note, or when the kept row is newer.
    func refreshNoteConflict(noteId: String, server: ServerNoteRow) throws {
        try checkWritable(userId)
        guard server.isLaunchEncrypted, let raw = server.updatedAt, let stamp = ServerStamp(raw) else { throw Failure.invalidEntry }
        try queue.write { db in
            guard let kept = try String.fetchOne(db, sql: "SELECT serverUpdatedAtRaw FROM noteConflicts WHERE noteId = ? AND serverDeleted = 0", arguments: [noteId]),
                  let keptStamp = ServerStamp(kept), stamp.milliseconds >= keptStamp.milliseconds
            else { return }
            try db.execute(
                sql: """
                UPDATE noteConflicts SET
                  serverUpdatedAtRaw = ?, serverPinned = ?, serverDeletedAt = ?, serverDisplayUpdatedAt = ?,
                  serverEncryptedPayload = ?, serverEncryptionIv = ?, serverEncryptionVersion = ?, serverContentHash = ?
                WHERE noteId = ?
                """,
                arguments: [
                    raw, server.pinned ?? false, server.deletedAt, server.displayUpdatedAt,
                    server.encryptedPayload, server.encryptionIv, server.encryptionVersion, server.contentHash, noteId,
                ]
            )
        }
    }

    /// `adoptServerMetadata`: copies metadata another device changed into the local
    /// note, unless this device has another write queued for it, which is newer intent.
    func adoptServerMetadata(noteId: String, clientMutationId: String, row: ServerNoteRow, fields: Set<NoteMetadataField>) throws {
        try checkWritable(userId)
        guard !fields.isEmpty else { return }
        var assignments: [String] = []
        var arguments: [(any DatabaseValueConvertible)?] = []
        if fields.contains(.pinned) {
            assignments.append("pinned = ?")
            arguments.append(row.pinned ?? false)
        }
        if fields.contains(.deletedAt) {
            assignments.append("deletedAt = ?")
            if let deletedAt = row.deletedAt {
                guard let ms = ServerTimestamp.milliseconds(deletedAt) else { throw Failure.invalidEntry }
                arguments.append(ms)
            } else {
                arguments.append(nil)
            }
        }
        if fields.contains(.displayUpdatedAt) {
            guard let text = row.displayUpdatedAt ?? row.updatedAt, let ms = ServerTimestamp.milliseconds(text) else { throw Failure.invalidEntry }
            assignments.append("updatedAt = ?")
            arguments.append(ms)
        }
        try queue.write { db in
            let newer = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM syncQueue WHERE entityType = 'note' AND entityId = ? AND clientMutationId <> ?",
                arguments: [noteId, clientMutationId]
            ) ?? 0
            guard newer == 0 else { return }
            try db.execute(
                sql: "UPDATE notes SET \(assignments.joined(separator: ", ")) WHERE id = ?",
                arguments: StatementArguments(arguments + [noteId])
            )
        }
    }

    /// `settleRebuiltNote`: after a rebuild, re-queue the note's tag links (the server's
    /// cascade deleted them) and drop its queued creates, blocked ones too, which the
    /// rebuild has made moot. A link already queued is compacted first, so a second
    /// rebuild adds no duplicate.
    @discardableResult
    func settleRebuiltNote(noteId: String, at date: Date) throws -> (tagLinks: Int, clearedCreates: Int) {
        try checkWritable(userId)
        let now = Self.milliseconds(date)
        return try queue.write { db in
            let links = try Self.requeueLinks(db, noteId: noteId, at: now)
            try db.execute(
                sql: "DELETE FROM syncQueue WHERE entityType = 'note' AND entityId = ? AND operation = 'create'",
                arguments: [noteId]
            )
            return (links, db.changesCount)
        }
    }

    /// The server version a write found in conflict, if one is kept.
    public func noteConflict(noteId: String) throws -> StoredNoteConflict? {
        try queue.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM noteConflicts WHERE noteId = ?", arguments: [noteId]).map(StoredNoteConflict.init(row:))
        }
    }

    // MARK: Tags

    /// `markTagSynced`.
    func markTagSynced(tagId: String, stamp: ServerStamp) throws {
        try checkWritable(userId)
        try queue.write { db in
            try db.execute(
                sql: "UPDATE tags SET syncStatus = 'synced', lastSyncedAt = ?, serverUpdatedAt = ? WHERE id = ?",
                arguments: [stamp.milliseconds, stamp.milliseconds, tagId]
            )
        }
    }

    /// A tag the server no longer has: the local row goes, as on the web.
    func deleteLocalTag(tagId: String) throws {
        try checkWritable(userId)
        try queue.write { db in
            // The server's delete cascaded to its links. Do the same here, and drop
            // queued links and writes for the tag: a link to a missing tag fails with
            // 23503 on every drain until it is stale-blocked. The web keeps them.
            try db.execute(sql: "DELETE FROM noteTags WHERE tagId = ?", arguments: [tagId])
            try db.execute(sql: "DELETE FROM syncQueue WHERE entityType = 'noteTag' AND entityId LIKE ?", arguments: ["%:\(tagId)"])
            try db.execute(sql: "DELETE FROM syncQueue WHERE entityType = 'tag' AND entityId = ?", arguments: [tagId])
            try db.execute(sql: "DELETE FROM tags WHERE id = ?", arguments: [tagId])
        }
    }

    /// iOS only. A tag create refused with `23505` clashed with a tag of the same name
    /// another device made (`UNIQUE(user_id, name)`). Adopt the server's tag: store it,
    /// re-point every local link and queued link from the local id to the server's,
    /// drop queued writes for the local tag, then delete the local duplicate. The local
    /// tag never reached the server, so nothing is deleted there.
    ///
    /// The duplicate is deleted only when no link still names it. If one does, the
    /// transaction rolls back with `tagStillLinked` and nothing changes.
    @discardableResult
    func repairTagNameClash(localTagId: String, server: ServerTagVersion, at date: Date) throws -> Int {
        try checkWritable(userId)
        guard Self.isLowercaseUUID(server.id), server.id != localTagId, let name = server.name, !name.isEmpty else {
            throw Failure.invalidEntry
        }
        let color = server.color.flatMap { TagColor.keys.contains($0) ? $0 : nil } ?? "stone"
        let now = Self.milliseconds(date)
        let serverTime = server.serverTime.flatMap(ServerStamp.init)
        let createdAt = server.createdAt.flatMap(ServerTimestamp.milliseconds) ?? now
        return try queue.write { db in
            try db.execute(
                sql: """
                INSERT OR IGNORE INTO tags (id, userId, name, color, createdAt, syncStatus, lastSyncedAt, serverUpdatedAt, localUpdatedAt)
                VALUES (?, ?, ?, ?, ?, 'synced', ?, ?, ?)
                """,
                arguments: [server.id, userId.value, name, color, createdAt, serverTime?.milliseconds, serverTime?.milliseconds, now]
            )

            // Links stored here.
            let noteIds = try String.fetchAll(db, sql: "SELECT noteId FROM noteTags WHERE tagId = ? ORDER BY noteId", arguments: [localTagId])
            var repointed = Set(noteIds)
            for noteId in noteIds {
                try db.execute(
                    sql: "INSERT OR IGNORE INTO noteTags (noteId, tagId, syncStatus, lastSyncedAt) VALUES (?, ?, 'pending', NULL)",
                    arguments: [noteId, server.id]
                )
                try db.execute(sql: "DELETE FROM noteTags WHERE noteId = ? AND tagId = ?", arguments: [noteId, localTagId])
            }

            // Queued links naming the local tag. An add is re-pointed; a remove is
            // dropped, because that link never existed on the server.
            let queued = try Row.fetchAll(
                db,
                sql: "SELECT entityId, operation FROM syncQueue WHERE entityType = 'noteTag' AND entityId LIKE ?",
                arguments: ["%:\(localTagId)"]
            )
            for entry in queued {
                let entityId: String = entry["entityId"]
                let operation: String = entry["operation"]
                if operation == QueueOperation.addTag.rawValue, let parts = Self.noteTagParts(entityId) {
                    repointed.insert(parts.noteId)
                }
            }
            try db.execute(
                sql: "DELETE FROM syncQueue WHERE entityType = 'noteTag' AND entityId LIKE ?",
                arguments: ["%:\(localTagId)"]
            )
            for noteId in repointed.sorted() {
                try Self.queueLink(db, .addTag, noteId: noteId, tagId: server.id, at: now)
            }

            // Queued writes for the local tag itself.
            try db.execute(sql: "DELETE FROM syncQueue WHERE entityType = 'tag' AND entityId = ?", arguments: [localTagId])

            try beforeDeletingRepairedTag?(db)
            let remaining = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM noteTags WHERE tagId = ?", arguments: [localTagId]) ?? 0
            guard remaining == 0 else { throw Failure.tagStillLinked }
            try db.execute(sql: "DELETE FROM tags WHERE id = ?", arguments: [localTagId])
            return repointed.count
        }
    }

    /// Compacts and queues one link operation, as `queueSyncOperation` does.
    static func queueLink(_ db: Database, _ operation: QueueOperation, noteId: String, tagId: String, at now: Int64) throws {
        let entityId = "\(noteId):\(tagId)"
        try compact(db, operation: operation, entityType: .noteTag, entityId: entityId)
        let payload = #"{"noteId":"\#(noteId)","tagId":"\#(tagId)"}"#
        try insertQueueEntry(db, operation: operation.rawValue, entityType: QueueEntityType.noteTag.rawValue, entityId: entityId, payload: payload, at: now)
    }

    // MARK: Minimal tag writes

    // The tag screens are 172-1. These two write a tag or a link and queue it, as
    // `createTagOffline` and `addTagToNoteOffline` do, so the write paths here can be
    // tested end to end.

    /// A new tag row, `pending`, and its queued create.
    func createTag(id: LowercaseUUID, name: String, color: String, at date: Date) throws {
        try checkWritable(userId)
        guard !name.isEmpty, name.utf16.count <= 20, TagColor.keys.contains(color) else { throw Failure.invalidEntry }
        let now = Self.milliseconds(date)
        let payload = String(decoding: try JSONSerialization.data(withJSONObject: ["name": name, "color": color], options: [.sortedKeys]), as: UTF8.self)
        try queue.write { db in
            try db.execute(
                sql: """
                INSERT INTO tags (id, userId, name, color, createdAt, syncStatus, lastSyncedAt, serverUpdatedAt, localUpdatedAt)
                VALUES (?, ?, ?, ?, ?, 'pending', NULL, NULL, ?)
                """,
                arguments: [id.value, userId.value, name, color, now, now]
            )
            try Self.insertQueueEntry(db, operation: "create", entityType: "tag", entityId: id.value, payload: payload, at: now)
        }
    }

    /// A new link row, `pending`, and its queued `add_tag`.
    func addTagToNote(noteId: LowercaseUUID, tagId: LowercaseUUID, at date: Date) throws {
        try checkWritable(userId)
        let now = Self.milliseconds(date)
        try queue.write { db in
            try db.execute(
                sql: "INSERT OR IGNORE INTO noteTags (noteId, tagId, syncStatus, lastSyncedAt) VALUES (?, ?, 'pending', NULL)",
                arguments: [noteId.value, tagId.value]
            )
            try Self.queueLink(db, .addTag, noteId: noteId.value, tagId: tagId.value, at: now)
        }
    }

    // MARK: Reading

    /// Whether `entry` is still in the queue as it was read. A drain sends from the
    /// queue as it stood when the run started; an entry compacted or re-pointed since
    /// then is stale.
    func queueEntryIsCurrent(_ entry: QueueEntryRow) throws -> Bool {
        try queue.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM syncQueue WHERE id = ? AND clientMutationId = ? AND status = 'pending'",
                arguments: [entry.id, entry.clientMutationId]
            ) ?? 0 > 0
        }
    }

    func tag(id: String) throws -> StoredTagRow? {
        try queue.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM tags WHERE id = ?", arguments: [id]).map(StoredTagRow.init(row:))
        }
    }

    func tags() throws -> [StoredTagRow] {
        try queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM tags ORDER BY id").map(StoredTagRow.init(row:))
        }
    }

    func noteTagLinks() throws -> [StoredNoteTagRow] {
        try queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM noteTags ORDER BY noteId, tagId").map(StoredNoteTagRow.init(row:))
        }
    }
}
