import Foundation
import GRDB
import YidhanCore

/// Why the store refused a pin, tag, trash or delete (172-1). Nothing was written.
public enum NoteMutationRefusal: Error, Equatable, Sendable {
    /// No such note here: another device deleted it, or it was never pulled.
    case noteMissing
    /// A permanent delete of a note with two versions waiting for the reader to choose
    /// (168-4). The other version may be the only copy, and the reader may not have seen
    /// it.
    case noteInConflict
    /// The note is in the trash. Only restore and permanent delete apply.
    case noteInTrash
    /// A permanent delete of a note that is not in the trash. The web offers it only in
    /// the faded view; this is the same rule, held here so no other path can skip it.
    case notInTrash
    /// No such tag here.
    case tagMissing
    /// The tag name breaks the 1 to 20 character rule, or another tag has it.
    case tagName(TagNameProblem)
}

/// The local writes behind pin, tags, trash and delete (milestone 172, session 1).
///
/// Web reference: `toggleNotePinOffline`, `softDeleteNoteOffline`, `restoreNoteOffline`,
/// `permanentDeleteNoteOffline`, `addTagToNoteOffline` and `removeTagFromNoteOffline` in
/// `offlineNotes.ts`; `createTagOffline`, `updateTagOffline` and `deleteTagOffline` in
/// `offlineTags.ts`.
///
/// Each one runs `checkWritable` first (the editing switch, the user, the schema gate),
/// then changes the row and queues its entry in one transaction: both or neither, so a
/// lock or a crash never leaves half of one. Each returns false when there was nothing
/// to change (a second tap), and then writes and queues nothing.
///
/// Where iOS differs from the web, on purpose:
/// - Pin, trash, restore and a tag change do not move the note's `updatedAt`. The web
///   moves it in IndexedDB only; the server's `display_updated_at` does not move, so the
///   next pull puts it back, and the web's list on screen does not move either.
/// - A note in conflict refuses a permanent delete, as on Android. It takes the others, as
///   on the web, and stays in conflict: none of them touches its words.
/// - A permanent delete also drops the note's queued link writes, and a tag delete its
///   queued link writes. The server's delete cascades to those links; sent afterwards,
///   each would fail with 23503 until it is stale-blocked.
extension LocalNoteDatabase {
    // MARK: Notes

    /// `toggleNotePinOffline`: sets `pinned` and queues one `pin`. The content version
    /// this device last saw (`lastSyncedAt`, `serverUpdatedAtRaw`, the hashes) is left
    /// alone (168-2's rule).
    @discardableResult
    public func setPinned(noteId: LowercaseUUID, pinned: Bool, at date: Date) throws -> Bool {
        try checkWritable(userId)
        let now = Self.milliseconds(date)
        return try queue.write { db in
            let row = try Self.mutableNote(db, noteId.value)
            guard row.deletedAt == nil else { throw NoteMutationRefusal.noteInTrash }
            guard row.pinned != pinned else { return false }
            try db.execute(
                sql: "UPDATE notes SET pinned = ?, localUpdatedAt = ?, syncStatus = CASE WHEN syncStatus = 'synced' THEN 'pending' ELSE syncStatus END WHERE id = ?",
                arguments: [pinned, now, noteId.value]
            )
            try Self.queueNote(db, .pin, noteId: noteId.value, payload: pinned ? #"{"pinned":true}"# : #"{"pinned":false}"#, at: now)
            return true
        }
    }

    /// `softDeleteNoteOffline`: moves the note to the trash and queues one `soft_delete`
    /// carrying the time.
    @discardableResult
    public func moveToTrash(noteId: LowercaseUUID, at date: Date) throws -> Bool {
        try checkWritable(userId)
        let now = Self.milliseconds(date)
        return try queue.write { db in
            let row = try Self.mutableNote(db, noteId.value)
            guard row.deletedAt == nil else { return false }
            try db.execute(
                sql: "UPDATE notes SET deletedAt = ?, localUpdatedAt = ?, syncStatus = CASE WHEN syncStatus = 'synced' THEN 'pending' ELSE syncStatus END WHERE id = ?",
                arguments: [now, now, noteId.value]
            )
            let payload = #"{"deletedAt":"\#(ServerTimestamp.isoString(milliseconds: now))"}"#
            try Self.queueNote(db, .softDelete, noteId: noteId.value, payload: payload, at: now)
            return true
        }
    }

    /// `restoreNoteOffline`: back to the library, and one `restore` queued.
    @discardableResult
    public func restoreFromTrash(noteId: LowercaseUUID, at date: Date) throws -> Bool {
        try checkWritable(userId)
        let now = Self.milliseconds(date)
        return try queue.write { db in
            let row = try Self.mutableNote(db, noteId.value)
            guard row.deletedAt != nil else { return false }
            try db.execute(
                sql: "UPDATE notes SET deletedAt = NULL, localUpdatedAt = ?, syncStatus = CASE WHEN syncStatus = 'synced' THEN 'pending' ELSE syncStatus END WHERE id = ?",
                arguments: [now, noteId.value]
            )
            try Self.queueNote(db, .restore, noteId: noteId.value, payload: "{}", at: now)
            return true
        }
    }

    /// `permanentDeleteNoteOffline`, for a note in the trash: the row, its links and
    /// every queued write for it go (a queued create too, blocked ones too), then one
    /// `delete` is queued. For a note that never reached the server the delete matches
    /// no row there, which is harmless; it is still sent, because a create whose reply
    /// was lost may have landed. Returns false when the note is already gone.
    @discardableResult
    public func deletePermanently(noteId: LowercaseUUID, at date: Date) throws -> Bool {
        try checkWritable(userId)
        let now = Self.milliseconds(date)
        return try queue.write { db in
            try Self.deleteFromTrash(db, noteId.value, at: now)
        }
    }

    /// "Delete all" in the faded view, for the notes it shows: each as
    /// `deletePermanently`, all in one transaction. A note in conflict, or one no longer
    /// in the trash, is left as it is. Returns how many were deleted.
    ///
    /// The web deletes every trashed row on the server in one request, online only
    /// (`emptyFadedNotes`). iOS queues one delete per note, so it works offline too, and
    /// it never deletes a note the reader was not shown: expired trash stays hidden.
    @discardableResult
    public func deletePermanently(noteIds: [LowercaseUUID], at date: Date) throws -> Int {
        try checkWritable(userId)
        let now = Self.milliseconds(date)
        return try queue.write { db in
            var deleted = 0
            for noteId in noteIds {
                do {
                    if try Self.deleteFromTrash(db, noteId.value, at: now) { deleted += 1 }
                } catch NoteMutationRefusal.noteInConflict, NoteMutationRefusal.notInTrash {
                    continue
                }
            }
            return deleted
        }
    }

    private static func deleteFromTrash(_ db: Database, _ noteId: String, at now: Int64) throws -> Bool {
        let row: (deletedAt: Int64?, pinned: Bool)
        do {
            row = try mutableNote(db, noteId)
            guard try !isInConflict(db, noteId) else { throw NoteMutationRefusal.noteInConflict }
        } catch NoteMutationRefusal.noteMissing {
            return false
        }
        guard row.deletedAt != nil else { throw NoteMutationRefusal.notInTrash }
        try db.execute(sql: "DELETE FROM notes WHERE id = ?", arguments: [noteId])
        try db.execute(sql: "DELETE FROM noteTags WHERE noteId = ?", arguments: [noteId])
        try db.execute(sql: "DELETE FROM syncQueue WHERE entityType = 'note' AND entityId = ?", arguments: [noteId])
        try db.execute(sql: "DELETE FROM syncQueue WHERE entityType = 'noteTag' AND substr(entityId, 1, 37) = ?", arguments: ["\(noteId):"])
        try insertQueueEntry(db, operation: QueueOperation.delete.rawValue, entityType: QueueEntityType.note.rawValue, entityId: noteId, payload: "{}", at: now)
        return true
    }

    /// The note's row, if it may take a pin, tag or trash: it is here.
    private static func mutableNote(_ db: Database, _ noteId: String) throws -> (deletedAt: Int64?, pinned: Bool) {
        guard let row = try Row.fetchOne(db, sql: "SELECT deletedAt, pinned FROM notes WHERE id = ?", arguments: [noteId]) else {
            throw NoteMutationRefusal.noteMissing
        }
        return (row["deletedAt"], row["pinned"])
    }

    private static func isInConflict(_ db: Database, _ noteId: String) throws -> Bool {
        let status = try String.fetchOne(db, sql: "SELECT syncStatus FROM notes WHERE id = ?", arguments: [noteId])
        return try status == "conflict" || hasConflictRecord(db, noteId)
    }

    /// Compacts and queues one note entry, as `queueSyncOperation` does.
    private static func queueNote(_ db: Database, _ operation: QueueOperation, noteId: String, payload: String, at now: Int64) throws {
        try compact(db, operation: operation, entityType: .note, entityId: noteId)
        try insertQueueEntry(db, operation: operation.rawValue, entityType: QueueEntityType.note.rawValue, entityId: noteId, payload: payload, at: now)
    }

    // MARK: A note's tags

    /// `addTagToNoteOffline`: one link, `pending`, and one `add_tag`. The batch barrier
    /// sends it only after the note and the tag exist on the server.
    @discardableResult
    public func addTag(tagId: LowercaseUUID, toNote noteId: LowercaseUUID, at date: Date) throws -> Bool {
        try checkWritable(userId)
        let now = Self.milliseconds(date)
        return try queue.write { db in
            let row = try Self.mutableNote(db, noteId.value)
            guard row.deletedAt == nil else { throw NoteMutationRefusal.noteInTrash }
            guard try Self.tagExists(db, tagId.value) else { throw NoteMutationRefusal.tagMissing }
            let linked = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM noteTags WHERE noteId = ? AND tagId = ?", arguments: [noteId.value, tagId.value]) ?? 0
            guard linked == 0 else { return false }
            try db.execute(
                sql: "INSERT INTO noteTags (noteId, tagId, syncStatus, lastSyncedAt) VALUES (?, ?, 'pending', NULL)",
                arguments: [noteId.value, tagId.value]
            )
            try Self.queueLink(db, .addTag, noteId: noteId.value, tagId: tagId.value, at: now)
            return true
        }
    }

    /// `removeTagFromNoteOffline`: the link goes, and one `remove_tag` is queued.
    @discardableResult
    public func removeTag(tagId: LowercaseUUID, fromNote noteId: LowercaseUUID, at date: Date) throws -> Bool {
        try checkWritable(userId)
        let now = Self.milliseconds(date)
        return try queue.write { db in
            let row = try Self.mutableNote(db, noteId.value)
            guard row.deletedAt == nil else { throw NoteMutationRefusal.noteInTrash }
            try db.execute(sql: "DELETE FROM noteTags WHERE noteId = ? AND tagId = ?", arguments: [noteId.value, tagId.value])
            guard db.changesCount > 0 else { return false }
            try Self.queueLink(db, .removeTag, noteId: noteId.value, tagId: tagId.value, at: now)
            return true
        }
    }

    // MARK: Tags

    /// Every tag here, by name, as the filter row and the tag control list them
    /// (`fetchTagsOffline`, sorted with `localeCompare`).
    public func tagList() throws -> [LibraryTag] {
        try queue.read { db in try Self.allTags(db) }
    }

    /// The tags on one note, by name.
    public func tags(ofNote noteId: LowercaseUUID) throws -> [LibraryTag] {
        try queue.read { db in
            try Row.fetchAll(db, sql: "SELECT t.id, t.name, t.color FROM tags t JOIN noteTags l ON l.tagId = t.id WHERE l.noteId = ?", arguments: [noteId.value])
                .map { LibraryTag(id: $0["id"], name: $0["name"], color: $0["color"]) }
                .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
        }
    }

    /// `createTagOffline`: checks the name rule against the tags here, then writes the
    /// tag, `pending`, and queues its create. New tags take the stored default colour.
    @discardableResult
    public func createTag(name: String, at date: Date) throws -> LibraryTag {
        try checkWritable(userId)
        let now = Self.milliseconds(date)
        let id = LowercaseUUID(UUID().uuidString)!
        return try queue.write { db in
            let trimmed = try Self.checkedName(db, name, excluding: nil)
            let color = TagDefaults.color
            try db.execute(
                sql: """
                INSERT INTO tags (id, userId, name, color, createdAt, syncStatus, lastSyncedAt, serverUpdatedAt, localUpdatedAt)
                VALUES (?, ?, ?, ?, ?, 'pending', NULL, NULL, ?)
                """,
                arguments: [id.value, userId.value, trimmed, color, now, now]
            )
            try Self.insertQueueEntry(db, operation: "create", entityType: "tag", entityId: id.value, payload: try Self.tagPayload(trimmed, color), at: now)
            return LibraryTag(id: id.value, name: trimmed, color: color)
        }
    }

    /// `updateTagOffline` with a new name: the colour stays. Returns false when the
    /// trimmed name is the one it has.
    @discardableResult
    public func renameTag(tagId: LowercaseUUID, to name: String, at date: Date) throws -> Bool {
        try checkWritable(userId)
        let now = Self.milliseconds(date)
        return try queue.write { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT name, color FROM tags WHERE id = ?", arguments: [tagId.value]) else {
                throw NoteMutationRefusal.tagMissing
            }
            let trimmed = try Self.checkedName(db, name, excluding: tagId.value)
            let current: String = row["name"]
            guard !current.utf16.elementsEqual(trimmed.utf16) else { return false }
            let color: String = row["color"]
            try db.execute(
                sql: "UPDATE tags SET name = ?, localUpdatedAt = ?, syncStatus = 'pending' WHERE id = ?",
                arguments: [trimmed, now, tagId.value]
            )
            try Self.compact(db, operation: .update, entityType: .tag, entityId: tagId.value)
            try Self.insertQueueEntry(db, operation: "update", entityType: "tag", entityId: tagId.value, payload: try Self.tagPayload(trimmed, color), at: now)
            return true
        }
    }

    /// `deleteTagOffline`: the tag, its links and its queued writes go (queued link
    /// writes too), then one tag `delete` is queued. Returns false when it is already
    /// gone here: another device deleted it and a pull removed it.
    @discardableResult
    public func deleteTag(tagId: LowercaseUUID, at date: Date) throws -> Bool {
        try checkWritable(userId)
        let now = Self.milliseconds(date)
        return try queue.write { db in
            guard try Self.tagExists(db, tagId.value) else { return false }
            try db.execute(sql: "DELETE FROM noteTags WHERE tagId = ?", arguments: [tagId.value])
            try db.execute(sql: "DELETE FROM syncQueue WHERE entityType = 'noteTag' AND substr(entityId, 38) = ?", arguments: [tagId.value])
            try db.execute(sql: "DELETE FROM syncQueue WHERE entityType = 'tag' AND entityId = ?", arguments: [tagId.value])
            try db.execute(sql: "DELETE FROM tags WHERE id = ?", arguments: [tagId.value])
            try Self.insertQueueEntry(db, operation: "delete", entityType: "tag", entityId: tagId.value, payload: "{}", at: now)
            return true
        }
    }

    /// Whether a tag delete is waiting to be sent. A tag create or rename that clashes
    /// on its name may be clashing with that tag, which is about to go.
    /// What this device still has queued for a tag's name: a rename or a delete, which
    /// may free the name another tag wants. `.pending` will be sent; `.blocked` waits
    /// for "Retry blocked changes"; nil, nothing.
    enum QueuedTagWrite: Equatable { case pending, blocked }

    func queuedTagWrite(tagId: String) throws -> QueuedTagWrite? {
        try queue.read { db in
            let statuses = try String.fetchAll(
                db,
                sql: "SELECT status FROM syncQueue WHERE entityType = 'tag' AND entityId = ? AND operation IN ('update', 'delete')",
                arguments: [tagId.lowercased()]
            )
            if statuses.contains("pending") { return .pending }
            return statuses.isEmpty ? nil : .blocked
        }
    }

    /// The name this device's tag table holds for a tag, or nil when it has no such tag.
    func localTagName(tagId: String) throws -> String? {
        try queue.read { db in
            try String.fetchOne(db, sql: "SELECT name FROM tags WHERE id = ?", arguments: [tagId.lowercased()])
        }
    }

    private static func tagExists(_ db: Database, _ tagId: String) throws -> Bool {
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tags WHERE id = ?", arguments: [tagId]) ?? 0 > 0
    }

    private static func allTags(_ db: Database) throws -> [LibraryTag] {
        try Row.fetchAll(db, sql: "SELECT id, name, color FROM tags")
            .map { LibraryTag(id: $0["id"], name: $0["name"], color: $0["color"]) }
            .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
    }

    private static func checkedName(_ db: Database, _ name: String, excluding tagId: String?) throws -> String {
        switch TagNameRule.validate(name, existing: try allTags(db), excluding: tagId) {
        case .success(let trimmed): return trimmed
        case .failure(let problem): throw NoteMutationRefusal.tagName(problem)
        }
    }

    private static func tagPayload(_ name: String, _ color: String) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: ["name": name, "color": color], options: [.sortedKeys]), as: UTF8.self)
    }

    // MARK: The trash

    /// The notes in the trash for the faded view, most recently deleted first, decrypted
    /// with `keys`. A note deleted more than 30 days ago is not read at all: it is hidden,
    /// and nothing here deletes it. A row whose ciphertext will not open is a locked
    /// note. A plaintext row fails the whole read, as the library does.
    public func fadedNotes(keys: MasterKey, keysUserId: LowercaseUUID, now: Date) throws -> [FadedNote] {
        let cutoff = FadedNoteRetention.cutoffMilliseconds(now: now)
        let (rows, conflicts, tags, links): ([StoredNoteRow], Set<String>, [String: LibraryTag], [(String, String)]) = try queue.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT * FROM notes WHERE deletedAt IS NOT NULL AND deletedAt >= ? ORDER BY deletedAt DESC, id",
                arguments: [cutoff]
            ).map(StoredNoteRow.init(row:))
            return (rows, try Self.conflictIds(db), try Self.tagsById(db), try Self.links(db))
        }
        let notes = try decryptForLibrary(rows, conflicts: conflicts, tags: tags, links: links, keys: keys, keysUserId: keysUserId)
        return zip(rows, notes).map { row, note in
            FadedNote(note: note, deletedAt: Date(timeIntervalSince1970: TimeInterval(row.deletedAt ?? 0) / 1000))
        }
    }
}
