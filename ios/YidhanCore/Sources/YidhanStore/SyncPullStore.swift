import Foundation
import GRDB
import YidhanCore

/// A server note a pull checked and will store: ciphertext and times only.
struct PulledNote: Equatable, Sendable {
    let id: String
    let pinned: Bool
    let deletedAt: Int64?
    let createdAt: Int64
    /// `display_updated_at`, or `updated_at` when the row has none. The library's date.
    let displayUpdatedAt: Int64
    /// The server's `updated_at`: the sync clock, kept apart from the display date.
    let stamp: ServerStamp
    let encryptedPayload: String
    let encryptionIv: String
    let encryptionVersion: Int
    let contentHash: String
}

/// A server tag a pull checked and will store.
struct PulledTag: Equatable, Sendable {
    let id: String
    let name: String
    let color: String
    let createdAt: Int64
    /// `updated_at`, or `created_at` when the row has none: the tag cursor's clock.
    let serverTime: Int64
}

/// One note-tag link, as the server lists it.
struct PulledLink: Hashable, Sendable {
    let noteId: String
    let tagId: String
    var key: String { "\(noteId):\(tagId)" }
}

/// Everything one pull read and checked. A nil part was not read whole, and is not
/// applied.
struct PullBatch: Sendable {
    var notes: [PulledNote]?
    var noteIds: Set<String>?
    var tags: [PulledTag]?
    var tagIds: Set<String>?
    var links: Set<PulledLink>?

    /// Deletions run only when all three membership scans read every page. One failed
    /// page anywhere and nothing is deleted, on any scan.
    var deletionsAllowed: Bool { noteIds != nil && tagIds != nil && links != nil }
}

/// What one pull changed in the store.
struct PullApplied: Equatable, Sendable {
    var pulledNotes = 0
    var deletedNotes = 0
    var pulledTags = 0
    var deletedTags = 0
    var linksAdded = 0
    var linksRemoved = 0
}

/// Where the next pull starts.
public struct PullCursors: Equatable, Sendable {
    /// The latest `lastSyncedAt` of a synced note, in milliseconds. Zero means a full pull.
    public let notes: Int64
    /// The latest `lastSyncedAt` of a synced tag. Zero means a full pull.
    public let tags: Int64
    /// A synced note has no confirmed content hash, so the notes pull reads every row.
    public let notesNeedConfirmation: Bool
}

/// The local side of a sync pull (milestone 168, session 3).
///
/// Web reference: the apply half of `doPullRemoteChanges` and `invalidateSyncPullCursors`
/// in `src/services/syncEngine.ts`, `upsertNoteFromServer` in `offlineNotes.ts`, and
/// `reconcileNoteTags` in `noteTagSync.ts`. Where iOS differs, the comment says so.
///
/// Each runs `checkWritable` first. `applyPull` is one transaction, so a lock, a crash or
/// an error leaves the whole pull applied or none of it. It never queues a write.
extension LocalNoteDatabase {
    /// `MIGRATION_SYNC_SENTINEL` in `offlineDb.ts`: a cursor that forces a full pull.
    public static let migrationSyncSentinel: Int64 = 1

    // MARK: Cursors

    /// The pull cursors. Each is the newest server `updated_at` a finished read of its
    /// table returned (`pullCursors` table, migration 3), or zero before the first one.
    /// iOS differs from the web, which takes the newest synced row's `lastSyncedAt`: a
    /// push moves that too. A pending or conflict row never moves a cursor either way.
    ///
    /// When a synced note has no confirmed content hash, the notes cursor is zero: read
    /// the server again before trusting a local "synced".
    public func pullCursors() throws -> PullCursors {
        try queue.read { db in
            let unconfirmed = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM notes WHERE syncStatus = 'synced' AND confirmedContentHash IS NULL") ?? 0
            let notes = try Int64.fetchOne(db, sql: "SELECT cursor FROM pullCursors WHERE entity = 'notes'") ?? 0
            let tags = try Int64.fetchOne(db, sql: "SELECT cursor FROM pullCursors WHERE entity = 'tags'") ?? 0
            return PullCursors(notes: unconfirmed > 0 ? 0 : notes, tags: tags, notesNeedConfirmation: unconfirmed > 0)
        }
    }

    /// `invalidateSyncPullCursors`: every synced note and tag gets the sentinel cursor,
    /// and so do both pull cursors, so the next pull reads every row.
    public func invalidatePullCursors() throws {
        try checkWritable(userId)
        try queue.write { db in
            try db.execute(sql: "UPDATE notes SET lastSyncedAt = ? WHERE syncStatus = 'synced'", arguments: [Self.migrationSyncSentinel])
            try db.execute(sql: "UPDATE tags SET lastSyncedAt = ? WHERE syncStatus = 'synced'", arguments: [Self.migrationSyncSentinel])
            for entity in ["notes", "tags"] {
                try db.execute(sql: "INSERT OR REPLACE INTO pullCursors (entity, cursor) VALUES (?, ?)", arguments: [entity, Self.migrationSyncSentinel])
            }
        }
    }

    /// Sets a pull cursor after a finished read. It moves forward to the newest
    /// `updated_at` read, but never past a row the read returned and the apply rule
    /// skipped (pending, conflict, queued): that row may settle to `synced` later with
    /// no new server write, a retried create or a resolved conflict, and must be read
    /// again until it is applied (review of #348). So with a skipped row the cursor
    /// stops one millisecond before the oldest one, and may move back.
    private static func setCursor(_ db: Database, _ entity: String, newestRead: Int64?, oldestSkipped: Int64?) throws {
        guard newestRead != nil || oldestSkipped != nil else { return }
        let existing = try Int64.fetchOne(db, sql: "SELECT cursor FROM pullCursors WHERE entity = ?", arguments: [entity]) ?? 0
        var cursor = max(existing, newestRead ?? 0)
        if let oldestSkipped { cursor = min(cursor, max(0, oldestSkipped - 1)) }
        try db.execute(sql: "INSERT OR REPLACE INTO pullCursors (entity, cursor) VALUES (?, ?)", arguments: [entity, cursor])
    }

    // MARK: The apply rule

    /// Whether a pulled server note may replace the local one.
    ///
    /// Never over unsynced work: a `pending` or `conflict` note, a note with any queued
    /// write (blocked ones too), or a note with a kept conflict version is left alone.
    /// Then `upsertNoteFromServer`'s rule: apply when the local note is synced, has no
    /// local edit time, or the server copy is newer. iOS differs from the web here: the
    /// web applies a newer server copy over a `pending` note and keeps it `pending`,
    /// which replaces unsynced words. iOS never does.
    static func shouldApplyServerNote(
        localStatus: String?,
        localUpdatedAt: Int64?,
        serverUpdatedAt: Int64,
        hasQueuedWrite: Bool,
        hasConflictRecord: Bool
    ) -> Bool {
        if hasQueuedWrite || hasConflictRecord { return false }
        guard let localStatus else { return true }
        if localStatus == "pending" || localStatus == "conflict" { return false }
        guard let localUpdatedAt else { return true }
        return localStatus == "synced" || serverUpdatedAt > localUpdatedAt
    }

    // MARK: Applying

    /// Stores one pull in one transaction: notes, note deletions, tags, tag deletions,
    /// then the link reconcile. Local state is read again inside the transaction, so an
    /// edit saved while the pull was on the network is seen and kept.
    func applyPull(_ batch: PullBatch, at date: Date) throws -> PullApplied {
        try checkWritable(userId)
        let now = Self.milliseconds(date)
        return try queue.write { db in
            var applied = PullApplied()
            let queuedNotes = Set(try String.fetchAll(db, sql: "SELECT DISTINCT entityId FROM syncQueue WHERE entityType = 'note'"))
            let conflicted = Set(try String.fetchAll(db, sql: "SELECT noteId FROM noteConflicts"))

            if let notes = batch.notes {
                var oldestSkipped: Int64?
                for note in notes {
                    let local = try Row.fetchOne(db, sql: "SELECT syncStatus, localUpdatedAt, lastSyncedAt, serverUpdatedAtRaw, confirmedContentHash, pinned, deletedAt, updatedAt FROM notes WHERE id = ?", arguments: [note.id])
                    // iOS addition: the row this device already holds, at the same
                    // server version. The millisecond cursor brings back the newest row
                    // on every pull, because Postgres keeps microseconds; skip the
                    // rewrite. Any server update moves `updated_at`. A cursor reset
                    // (`invalidatePullCursors`) is still rewritten, so the cursor heals.
                    // So is a row whose metadata differs: a create settled from the
                    // server's stamp alone took the version but not a pin or trash
                    // another device made (review of #348).
                    if let local {
                        let status: String = local["syncStatus"]
                        let raw: String? = local["serverUpdatedAtRaw"]
                        let confirmed: String? = local["confirmedContentHash"]
                        let cursor: Int64? = local["lastSyncedAt"]
                        let pinned: Bool = local["pinned"]
                        let deletedAt: Int64? = local["deletedAt"]
                        let display: Int64 = local["updatedAt"]
                        if status == "synced", raw == note.stamp.raw, confirmed == note.contentHash,
                           cursor == note.stamp.milliseconds, pinned == note.pinned,
                           deletedAt == note.deletedAt, display == note.displayUpdatedAt { continue }
                    }
                    guard Self.shouldApplyServerNote(
                        localStatus: local?["syncStatus"],
                        localUpdatedAt: local?["localUpdatedAt"],
                        serverUpdatedAt: note.stamp.milliseconds,
                        hasQueuedWrite: queuedNotes.contains(note.id),
                        hasConflictRecord: conflicted.contains(note.id)
                    ) else {
                        oldestSkipped = min(oldestSkipped ?? note.stamp.milliseconds, note.stamp.milliseconds)
                        continue
                    }
                    try Self.storeServerNote(db, note, userId: userId.value)
                    applied.pulledNotes += 1
                }
                try Self.setCursor(db, "notes", newestRead: notes.map(\.stamp.milliseconds).max(), oldestSkipped: oldestSkipped)
            }

            if batch.deletionsAllowed, let serverIds = batch.noteIds {
                let synced = try String.fetchAll(db, sql: "SELECT id FROM notes WHERE syncStatus = 'synced' ORDER BY id")
                for id in synced where !serverIds.contains(id) && !queuedNotes.contains(id) && !conflicted.contains(id) {
                    // The server's delete cascaded to the note's links. Do the same, and
                    // drop queued link writes for the note: with the note gone on the
                    // server they can only fail with 23503 until they block (review of
                    // #348). The note itself had no unsynced work.
                    try Self.dropLinks(db, column: "noteId", id: id, entitySuffix: nil, entityPrefix: "\(id):")
                    try db.execute(sql: "DELETE FROM notes WHERE id = ?", arguments: [id])
                    applied.deletedNotes += 1
                }
            }

            let queuedTags = Set(try String.fetchAll(db, sql: "SELECT DISTINCT entityId FROM syncQueue WHERE entityType = 'tag'"))

            if let tags = batch.tags {
                var oldestSkipped: Int64?
                for tag in tags {
                    let local = try Row.fetchOne(db, sql: "SELECT syncStatus, name, color FROM tags WHERE id = ?", arguments: [tag.id])
                    let localStatus: String? = local?["syncStatus"]
                    if queuedTags.contains(tag.id) || (localStatus != nil && localStatus != "synced") {
                        oldestSkipped = min(oldestSkipped ?? tag.serverTime, tag.serverTime)
                        continue
                    }
                    if let local {
                        let name: String = local["name"]
                        let color: String = local["color"]
                        if name == tag.name, color == tag.color {
                            // No change: move the cursor only, as the web does.
                            try db.execute(
                                sql: "UPDATE tags SET lastSyncedAt = ?, serverUpdatedAt = ? WHERE id = ?",
                                arguments: [tag.serverTime, tag.serverTime, tag.id]
                            )
                            continue
                        }
                    }
                    try db.execute(
                        sql: """
                        INSERT INTO tags (id, userId, name, color, createdAt, syncStatus, lastSyncedAt, serverUpdatedAt, localUpdatedAt)
                        VALUES (?, ?, ?, ?, ?, 'synced', ?, ?, ?)
                        ON CONFLICT(id) DO UPDATE SET
                          name = excluded.name, color = excluded.color, createdAt = excluded.createdAt,
                          syncStatus = 'synced', lastSyncedAt = excluded.lastSyncedAt,
                          serverUpdatedAt = excluded.serverUpdatedAt, localUpdatedAt = excluded.localUpdatedAt
                        """,
                        arguments: [tag.id, userId.value, tag.name, tag.color, tag.createdAt, tag.serverTime, tag.serverTime, tag.serverTime]
                    )
                    applied.pulledTags += 1
                }
                try Self.setCursor(db, "tags", newestRead: tags.map(\.serverTime).max(), oldestSkipped: oldestSkipped)
            }

            if batch.deletionsAllowed, let serverIds = batch.tagIds {
                let synced = try String.fetchAll(db, sql: "SELECT id FROM tags WHERE syncStatus = 'synced' ORDER BY id")
                for id in synced where !serverIds.contains(id) && !queuedTags.contains(id) {
                    // The server's delete cascaded to the tag's links. Do the same, and
                    // drop queued link writes naming the tag, which can only fail with
                    // 23503 now, as `deleteLocalTag` does (168-2). The web keeps them.
                    try Self.dropLinks(db, column: "tagId", id: id, entitySuffix: ":\(id)", entityPrefix: nil)
                    try db.execute(sql: "DELETE FROM tags WHERE id = ?", arguments: [id])
                    applied.deletedTags += 1
                }
            }

            let queuedLinks = Set(try String.fetchAll(db, sql: "SELECT DISTINCT entityId FROM syncQueue WHERE entityType = 'noteTag'"))
            if let links = batch.links {
                let counts = try Self.reconcileLinks(
                    db, server: links, queuedLinks: queuedLinks, queuedNotes: queuedNotes.union(conflicted),
                    queuedTags: queuedTags, removals: batch.deletionsAllowed, at: now
                )
                applied.linksAdded = counts.added
                applied.linksRemoved = counts.removed
            }
            return applied
        }
    }

    /// Deletes every link row of a note or tag the server deleted, and every queued link
    /// write for it.
    static func dropLinks(_ db: Database, column: String, id: String, entitySuffix: String?, entityPrefix: String?) throws {
        try db.execute(sql: "DELETE FROM noteTags WHERE \(column) = ?", arguments: [id])
        let pattern = entitySuffix.map { "%\($0)" } ?? "\(entityPrefix ?? "")%"
        try db.execute(sql: "DELETE FROM syncQueue WHERE entityType = 'noteTag' AND entityId LIKE ?", arguments: [pattern])
    }

    /// Writes one pulled note as `synced`, with the server's hash as the confirmed one,
    /// so "synced" always means the local hash is the server's.
    static func storeServerNote(_ db: Database, _ note: PulledNote, userId: String) throws {
        try db.execute(
            sql: """
            INSERT INTO notes (
              id, userId, pinned, deletedAt, createdAt, updatedAt, syncStatus,
              lastSyncedAt, serverUpdatedAt, serverUpdatedAtRaw, localUpdatedAt,
              encryptedPayload, encryptionIv, encryptionVersion, contentHash, confirmedContentHash
            ) VALUES (?, ?, ?, ?, ?, ?, 'synced', ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
              pinned = excluded.pinned, deletedAt = excluded.deletedAt, createdAt = excluded.createdAt,
              updatedAt = excluded.updatedAt, syncStatus = 'synced',
              lastSyncedAt = excluded.lastSyncedAt, serverUpdatedAt = excluded.serverUpdatedAt,
              serverUpdatedAtRaw = excluded.serverUpdatedAtRaw, localUpdatedAt = excluded.localUpdatedAt,
              encryptedPayload = excluded.encryptedPayload, encryptionIv = excluded.encryptionIv,
              encryptionVersion = excluded.encryptionVersion, contentHash = excluded.contentHash,
              confirmedContentHash = excluded.confirmedContentHash
            """,
            arguments: [
                note.id, userId, note.pinned, note.deletedAt, note.createdAt, note.displayUpdatedAt,
                note.stamp.milliseconds, note.stamp.milliseconds, note.stamp.raw, note.stamp.milliseconds,
                note.encryptedPayload, note.encryptionIv, note.encryptionVersion, note.contentHash, note.contentHash,
            ]
        )
    }

    /// `reconcileNoteTags` over the full link list, or over one note's links when
    /// `onlyNote` is set (a realtime link event, 168-4: the web's
    /// `reconcileNoteTags(userId, noteId)`). The rule is the same either way.
    ///
    /// A link is left alone, both ways, while it has local work: a queued link write, a
    /// local link that is not synced, or a note or tag with unsynced work (not synced,
    /// a queued write, or a kept conflict). Otherwise a server link is added when its
    /// note is stored here, and a local link the server no longer lists is removed when
    /// removals are allowed (every scan read whole). iOS differs from the web, which
    /// checks the link alone: a pull never changes the tags of a note or tag that has
    /// unsynced work.
    ///
    /// A local link that is not synced, has nothing queued and is on the server was sent:
    /// earlier builds did not mark it. It becomes synced here, whatever its note's state,
    /// as that changes no tags. The web also keeps a link sent while the rows were being
    /// read; here the engine never runs a push during a pull or a link event.
    static func reconcileLinks(
        _ db: Database,
        server allServer: Set<PulledLink>,
        queuedLinks: Set<String>,
        queuedNotes: Set<String>,
        queuedTags: Set<String>,
        removals: Bool,
        at now: Int64,
        onlyNote: String? = nil
    ) throws -> (added: Int, removed: Int) {
        let server = onlyNote.map { note in allServer.filter { $0.noteId == note } } ?? allServer
        let local = try onlyNote.map { note in
            try Row.fetchAll(db, sql: "SELECT noteId, tagId, syncStatus FROM noteTags WHERE noteId = ? ORDER BY noteId, tagId", arguments: [note])
        } ?? Row.fetchAll(db, sql: "SELECT noteId, tagId, syncStatus FROM noteTags ORDER BY noteId, tagId")
        var linkWork = queuedLinks
        var held = Set<String>()
        for row in local {
            let link = PulledLink(noteId: row["noteId"], tagId: row["tagId"])
            held.insert(link.key)
            let status: String = row["syncStatus"]
            guard status != "synced", !queuedLinks.contains(link.key) else { continue }
            if server.contains(link) {
                try db.execute(
                    sql: "UPDATE noteTags SET syncStatus = 'synced', lastSyncedAt = ? WHERE noteId = ? AND tagId = ?",
                    arguments: [now, link.noteId, link.tagId]
                )
            } else {
                linkWork.insert(link.key)
            }
        }
        var storedNotes = Set<String>()
        var busyNotes = queuedNotes
        for row in try Row.fetchAll(db, sql: "SELECT id, syncStatus FROM notes") {
            let id: String = row["id"]
            let status: String = row["syncStatus"]
            storedNotes.insert(id)
            if status != "synced" { busyNotes.insert(id) }
        }
        var busyTags = queuedTags
        for row in try Row.fetchAll(db, sql: "SELECT id, syncStatus FROM tags WHERE syncStatus <> 'synced'") {
            busyTags.insert(row["id"])
        }
        func hasLocalWork(_ link: PulledLink) -> Bool {
            linkWork.contains(link.key) || busyNotes.contains(link.noteId) || busyTags.contains(link.tagId)
        }

        var added = 0
        for link in server.sorted(by: { $0.key < $1.key }) {
            guard storedNotes.contains(link.noteId), !held.contains(link.key), !hasLocalWork(link) else { continue }
            try db.execute(
                sql: "INSERT INTO noteTags (noteId, tagId, syncStatus, lastSyncedAt) VALUES (?, ?, 'synced', ?)",
                arguments: [link.noteId, link.tagId, now]
            )
            added += 1
        }

        var removed = 0
        if removals {
            for row in local {
                let link = PulledLink(noteId: row["noteId"], tagId: row["tagId"])
                guard !server.contains(link), !hasLocalWork(link) else { continue }
                try db.execute(sql: "DELETE FROM noteTags WHERE noteId = ? AND tagId = ?", arguments: [link.noteId, link.tagId])
                removed += 1
            }
        }
        return (added, removed)
    }
}
