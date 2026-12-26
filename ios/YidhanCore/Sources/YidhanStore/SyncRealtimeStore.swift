import Foundation
import GRDB
import YidhanCore

/// What one realtime event did to the store.
public enum RealtimeApplied: Equatable, Sendable {
    /// The row was written or deleted.
    case applied
    /// The store already holds this server version: this device's own write coming
    /// back, or a repeat. Nothing was written.
    case unchanged
    /// The server version is older than the one the store holds (it was queued behind a
    /// pull that read a newer one). Nothing was written.
    case stale
    /// The local row has unsynced work, so it was left alone.
    case skippedLocalWork
    /// A delete of a note with unsynced work: the note was kept and marked as a delete
    /// conflict. The conflict screen should be offered.
    case conflictRecorded
    /// The event names a note or tag this device does not have (a delete, or a link
    /// event). Nothing was written.
    case notHeld
    /// A link event: how many local links the per-note reconcile added and removed.
    case links(added: Int, removed: Int)
}

/// Why a realtime row was refused. Nothing from it was applied.
public enum RealtimeRefusal: Error, Equatable, Sendable {
    /// A note row with plaintext in it or without its encryption fields. A data
    /// incident: the row is refused, never stored.
    case plaintextServerNote(id: String)
    /// A row for another user, or one that does not say whose it is.
    case anotherUsersRow(id: String)
    /// A row missing a field the store needs, or with a field it cannot read.
    case malformedRow(id: String)
}

/// The local side of realtime (milestone 168, session 4).
///
/// Web reference: `upsertNoteFromServer`, `deleteNoteFromServer`, `upsertTagFromServer`
/// and `deleteTagFromServer` in `src/services/offlineNotes.ts`, and the per-note
/// `reconcileNoteTags` in `src/services/noteTagSync.ts`.
///
/// Each runs `checkWritable` first (`EditingPermission`, the user, the schema gate) and is
/// one transaction. None queues a write, so an echo of this device's own write cannot
/// loop. None moves a pull cursor: realtime can miss events, and the next pull must still
/// read everything after its cursor. The engine runs these on its one queue, never inside
/// a pull or a push (`SyncEngine+Realtime.swift`).
extension LocalNoteDatabase {
    // MARK: Row checks

    /// The checks a pull makes on a note row, for one realtime row: the user, plaintext,
    /// then every field the store needs (`SyncPuller.checkedNote`). A row in an
    /// encryption format this build cannot open passes and is stored as it is; it shows
    /// as a locked note.
    func checkedRealtimeNote(_ row: ServerNoteRow) throws -> PulledNote {
        guard let owner = row.userId, owner.lowercased() == userId.value else { throw RealtimeRefusal.anotherUsersRow(id: row.id) }
        guard row.isLaunchEncrypted else { throw RealtimeRefusal.plaintextServerNote(id: row.id) }
        do {
            return try SyncPuller.checkedNote(row)
        } catch {
            throw RealtimeRefusal.malformedRow(id: row.id)
        }
    }

    func checkedRealtimeTag(_ row: ServerTagVersion, owner: String?) throws -> PulledTag {
        guard let owner, owner.lowercased() == userId.value else { throw RealtimeRefusal.anotherUsersRow(id: row.id) }
        do {
            return try SyncPuller.checkedTag(row)
        } catch {
            throw RealtimeRefusal.malformedRow(id: row.id)
        }
    }

    // MARK: Notes

    /// `upsertNoteFromServer`, with the pull's apply rule, so realtime and pull agree.
    ///
    /// Applies when the local note is synced, has no local edit time, or the server copy
    /// is newer, and never over unsynced work: a `pending` or `conflict` note, a note with
    /// a queued write (blocked ones too) or a kept conflict version is left alone
    /// (`shouldApplyServerNote`). iOS is stricter than the web in three places:
    /// - The web applies a newer server copy over a `pending` note and keeps it
    ///   `pending`, which replaces unsynced words. iOS never does.
    /// - A synced note already at this server version (same `updated_at` to the
    ///   millisecond, same content hash, pin and trash) is not rewritten: that is this
    ///   device's own write coming back. The display date is left out of the match, as
    ///   the server's trigger moves it on every update; the next pull settles it.
    /// - A synced note whose server version is newer than the event's is not rewritten:
    ///   the event waited behind a pull that stored the newer one.
    @discardableResult
    public func applyRealtimeNote(_ row: ServerNoteRow) throws -> RealtimeApplied {
        try checkWritable(userId)
        let note = try checkedRealtimeNote(row)
        return try queue.write { db in
            let local = try Row.fetchOne(db, sql: "SELECT syncStatus, localUpdatedAt, serverUpdatedAt, confirmedContentHash, pinned, deletedAt FROM notes WHERE id = ?", arguments: [note.id])
            let queued = try Self.hasQueuedNoteWrite(db, note.id)
            let conflicted = try Self.hasConflictRecord(db, note.id)
            if let local, !queued, !conflicted {
                let status: String = local["syncStatus"]
                let serverAt: Int64? = local["serverUpdatedAt"]
                let confirmed: String? = local["confirmedContentHash"]
                let pinned: Bool = local["pinned"]
                let deletedAt: Int64? = local["deletedAt"]
                if status == "synced" {
                    if serverAt == note.stamp.milliseconds, confirmed == note.contentHash, pinned == note.pinned, deletedAt == note.deletedAt {
                        return .unchanged
                    }
                    if let serverAt, serverAt > note.stamp.milliseconds { return .stale }
                }
            }
            guard Self.shouldApplyServerNote(
                localStatus: local?["syncStatus"],
                localUpdatedAt: local?["localUpdatedAt"],
                serverUpdatedAt: note.stamp.milliseconds,
                hasQueuedWrite: queued,
                hasConflictRecord: conflicted
            ) else { return .skippedLocalWork }
            try Self.storeServerNote(db, note, userId: userId.value)
            return .applied
        }
    }

    /// `deleteNoteFromServer`. A note with unsynced work (not `synced`, a queued note
    /// write, or a kept conflict version) is kept and becomes a delete conflict: the
    /// note reads `conflict` and `noteConflicts` records that the other device deleted
    /// it, replacing a content conflict kept before, whose server row is gone now. A
    /// synced note is removed with its links and every queued link write naming it, as
    /// the pull's scan removes it. A note this device never had changes nothing.
    @discardableResult
    public func applyRealtimeNoteDelete(id: String, at date: Date) throws -> RealtimeApplied {
        try checkWritable(userId)
        guard Self.isLowercaseUUID(id) else { throw RealtimeRefusal.malformedRow(id: id) }
        let now = Self.milliseconds(date)
        return try queue.write { db in
            guard let status = try String.fetchOne(db, sql: "SELECT syncStatus FROM notes WHERE id = ?", arguments: [id]) else {
                return .notHeld
            }
            let queued = try Self.hasQueuedNoteWrite(db, id)
            let conflicted = try Self.hasConflictRecord(db, id)
            if status != "synced" || queued || conflicted {
                try db.execute(sql: "UPDATE notes SET syncStatus = 'conflict' WHERE id = ?", arguments: [id])
                try db.execute(
                    sql: "INSERT OR REPLACE INTO noteConflicts (noteId, serverDeleted, serverPinned, detectedAt) VALUES (?, 1, 0, ?)",
                    arguments: [id, now]
                )
                return .conflictRecorded
            }
            try Self.dropLinks(db, column: "noteId", id: id, entitySuffix: nil, entityPrefix: "\(id):")
            try db.execute(sql: "DELETE FROM notes WHERE id = ?", arguments: [id])
            return .applied
        }
    }

    // MARK: Tags

    /// `upsertTagFromServer`, with the pull's local-work rule: a tag with a queued write
    /// or a local status other than `synced` is left alone. iOS also leaves a synced tag
    /// alone when it already has this name and colour (no rewrite for an echo), or when
    /// its server time is newer than the event's.
    @discardableResult
    public func applyRealtimeTag(_ row: ServerTagVersion, owner: String?) throws -> RealtimeApplied {
        try checkWritable(userId)
        let tag = try checkedRealtimeTag(row, owner: owner)
        return try queue.write { db in
            let local = try Row.fetchOne(db, sql: "SELECT syncStatus, name, color, serverUpdatedAt FROM tags WHERE id = ?", arguments: [tag.id])
            let queued = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM syncQueue WHERE entityType = 'tag' AND entityId = ?", arguments: [tag.id]) ?? 0
            let localStatus: String? = local?["syncStatus"]
            if queued > 0 || (localStatus != nil && localStatus != "synced") { return .skippedLocalWork }
            if let local {
                let name: String = local["name"]
                let color: String = local["color"]
                let serverAt: Int64? = local["serverUpdatedAt"]
                // An older event never applies, even when it matches what is stored.
                if let serverAt, serverAt > tag.serverTime { return .stale }
                if name == tag.name, color == tag.color {
                    // No rewrite, but the stamp moves to this newer version, so a
                    // delayed older rename that arrives next is seen as stale.
                    if serverAt == nil || serverAt! < tag.serverTime {
                        try db.execute(
                            sql: "UPDATE tags SET serverUpdatedAt = ?, lastSyncedAt = ? WHERE id = ?",
                            arguments: [tag.serverTime, tag.serverTime, tag.id]
                        )
                    }
                    return .unchanged
                }
            }
            try db.execute(
                sql: """
                INSERT INTO tags (id, userId, name, color, createdAt, syncStatus, lastSyncedAt, serverUpdatedAt, localUpdatedAt)
                VALUES (?, ?, ?, ?, ?, 'synced', ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                  name = excluded.name, color = excluded.color,
                  syncStatus = 'synced', lastSyncedAt = excluded.lastSyncedAt,
                  serverUpdatedAt = excluded.serverUpdatedAt
                """,
                arguments: [tag.id, userId.value, tag.name, tag.color, tag.createdAt, tag.serverTime, tag.serverTime, tag.serverTime]
            )
            return .applied
        }
    }

    /// `deleteTagFromServer`, with the pull's rule: a tag with a queued write or a local
    /// status other than `synced` is left alone (the web deletes it anyway). Otherwise
    /// the tag goes with its links and every queued link write naming it.
    @discardableResult
    public func applyRealtimeTagDelete(id: String) throws -> RealtimeApplied {
        try checkWritable(userId)
        guard Self.isLowercaseUUID(id) else { throw RealtimeRefusal.malformedRow(id: id) }
        return try queue.write { db in
            guard let status = try String.fetchOne(db, sql: "SELECT syncStatus FROM tags WHERE id = ?", arguments: [id]) else {
                return .notHeld
            }
            let queued = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM syncQueue WHERE entityType = 'tag' AND entityId = ?", arguments: [id]) ?? 0
            if status != "synced" || queued > 0 { return .skippedLocalWork }
            try Self.dropLinks(db, column: "tagId", id: id, entitySuffix: ":\(id)", entityPrefix: nil)
            try db.execute(sql: "DELETE FROM tags WHERE id = ?", arguments: [id])
            return .applied
        }
    }

    // MARK: Links

    /// Whether the store holds a note. A link event for a note it does not have is
    /// skipped before any read, as the web skips it.
    public func holdsNote(id: String) throws -> Bool {
        try queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM notes WHERE id = ?", arguments: [id]) ?? 0 > 0
        }
    }

    /// The per-note `reconcileNoteTags`: `links` is every link the server lists for
    /// `noteId`, read whole. The same rule as the pull's full reconcile: a link with local
    /// work (a queued link write, a link not synced, or a note or tag with unsynced work)
    /// is left alone both ways, and a sent link still marked pending becomes synced.
    @discardableResult
    public func applyRealtimeNoteLinks(noteId: String, links: [ServerNoteTagRow], at date: Date) throws -> RealtimeApplied {
        try checkWritable(userId)
        guard Self.isLowercaseUUID(noteId) else { throw RealtimeRefusal.malformedRow(id: noteId) }
        var server = Set<PulledLink>()
        for row in links {
            guard row.noteId == noteId, Self.isLowercaseUUID(row.tagId) else { throw RealtimeRefusal.malformedRow(id: noteId) }
            server.insert(PulledLink(noteId: row.noteId, tagId: row.tagId))
        }
        let now = Self.milliseconds(date)
        return try queue.write { db in
            guard try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM notes WHERE id = ?", arguments: [noteId]) ?? 0 > 0 else { return .notHeld }
            let queuedNotes = Set(try String.fetchAll(db, sql: "SELECT DISTINCT entityId FROM syncQueue WHERE entityType = 'note'"))
            let conflicted = Set(try String.fetchAll(db, sql: "SELECT noteId FROM noteConflicts"))
            let queuedTags = Set(try String.fetchAll(db, sql: "SELECT DISTINCT entityId FROM syncQueue WHERE entityType = 'tag'"))
            let queuedLinks = Set(try String.fetchAll(db, sql: "SELECT DISTINCT entityId FROM syncQueue WHERE entityType = 'noteTag'"))
            let counts = try Self.reconcileLinks(
                db, server: server, queuedLinks: queuedLinks, queuedNotes: queuedNotes.union(conflicted),
                queuedTags: queuedTags, removals: true, at: now, onlyNote: noteId
            )
            return .links(added: counts.added, removed: counts.removed)
        }
    }

    // MARK: Helpers

    static func hasQueuedNoteWrite(_ db: Database, _ noteId: String) throws -> Bool {
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM syncQueue WHERE entityType = 'note' AND entityId = ?", arguments: [noteId]) ?? 0 > 0
    }

    static func hasConflictRecord(_ db: Database, _ noteId: String) throws -> Bool {
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM noteConflicts WHERE noteId = ?", arguments: [noteId]) ?? 0 > 0
    }
}
