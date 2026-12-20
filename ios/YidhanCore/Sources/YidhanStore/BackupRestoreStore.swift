import Foundation
import GRDB
import YidhanCore

/// What one restore wrote.
public struct RestoreWriteResult: Equatable, Sendable {
    public let notes: Int
    public let newTags: Int
    public let links: Int
}

extension LocalNoteDatabase {
    /// Writes a prepared restore: the tags the account lacks, every note, and every link,
    /// each with its queued entry, in one transaction. All of it or none of it: a lock, a
    /// crash or a refused write leaves the library and the queue as they were.
    ///
    /// The web's import (`importFile`, `createEncryptedNotesBatch`), in its order:
    /// - Each of the file's tags matches a tag here by name, ignoring case, and is never
    ///   changed. A tag with no match is created, `pending`, with its colour. A new name
    ///   that a tag here or an earlier new one already has, ignoring case, refuses the
    ///   whole restore (`BackupRestorePlan.resolveTags`), where the web's import stops
    ///   part way.
    /// - Every note is new, with a new id: `pending`, its `pinned` and its two dates from
    ///   the file, and a `create` that carries them, so the server keeps the file's
    ///   chronology. A note already here is never matched, merged, opened or overwritten;
    ///   restoring the same backup twice gives two copies, as on the web.
    /// - Each link is `pending` with an `add_tag`, queued after the notes and tags, so the
    ///   batch barrier sends it once both exist on the server.
    public func restoreBackup(_ restore: PreparedRestore, at date: Date) throws -> RestoreWriteResult {
        try checkWritable(restore.userId)
        let now = Self.milliseconds(date)
        return try queue.write { db in
            let existing = try Row.fetchAll(db, sql: "SELECT id, name FROM tags").map { (id: $0["id"] as String, name: $0["name"] as String) }
            let resolved = try BackupRestorePlan.resolveTags(restore.tags, existingNames: existing.map(\.name))
            // Keyed by code units, as the web's `Map` is.
            var tagIds: [[UInt16]: String] = [:]
            var newTags = 0
            for (tag, match) in zip(restore.tags, resolved) {
                if let match {
                    tagIds[Array(tag.key.utf16)] = existing[match].id
                    continue
                }
                guard !tag.name.isEmpty, tag.name.utf16.count <= TagNameRule.maxLength, TagColor.keys.contains(tag.color) else {
                    throw Failure.invalidEntry
                }
                let id = LowercaseUUID(UUID()).value
                try db.execute(
                    sql: """
                    INSERT INTO tags (id, userId, name, color, createdAt, syncStatus, lastSyncedAt, serverUpdatedAt, localUpdatedAt)
                    VALUES (?, ?, ?, ?, ?, 'pending', NULL, NULL, ?)
                    """,
                    arguments: [id, userId.value, tag.name, tag.color, now, now]
                )
                let payload = String(decoding: try JSONSerialization.data(withJSONObject: ["name": tag.name, "color": tag.color], options: [.sortedKeys]), as: UTF8.self)
                try Self.insertQueueEntry(db, operation: "create", entityType: "tag", entityId: id, payload: payload, at: now)
                tagIds[Array(tag.key.utf16)] = id
                newTags += 1
            }

            for note in restore.notes {
                let created = Self.milliseconds(note.createdAt)
                let updated = Self.milliseconds(note.updatedAt)
                try db.execute(
                    sql: """
                    INSERT INTO notes (
                      id, userId, pinned, deletedAt, createdAt, updatedAt, syncStatus,
                      lastSyncedAt, serverUpdatedAt, localUpdatedAt,
                      encryptedPayload, encryptionIv, encryptionVersion, contentHash, confirmedContentHash
                    ) VALUES (?, ?, ?, NULL, ?, ?, 'pending', NULL, NULL, ?, ?, ?, ?, ?, NULL)
                    """,
                    arguments: [
                        note.noteId.value, restore.userId.value, note.pinned, created, updated, now,
                        note.encrypted.ciphertext, note.encrypted.iv, note.encrypted.version, note.encrypted.contentHash,
                    ]
                )
                try Self.insertQueueEntry(
                    db, operation: "create", entityType: "note", entityId: note.noteId.value,
                    payload: Self.restoredNotePayload(note), at: now
                )
            }

            try betweenRowAndQueue?(db)

            var links = 0
            for note in restore.notes {
                var linked: Set<String> = []
                for key in note.tagKeys {
                    guard let tagId = tagIds[Array(key.utf16)], linked.insert(tagId).inserted else { continue }
                    try db.execute(
                        sql: "INSERT INTO noteTags (noteId, tagId, syncStatus, lastSyncedAt) VALUES (?, ?, 'pending', NULL)",
                        arguments: [note.noteId.value, tagId]
                    )
                    try Self.queueLink(db, .addTag, noteId: note.noteId.value, tagId: tagId, at: now)
                    links += 1
                }
            }
            return RestoreWriteResult(notes: restore.notes.count, newTags: newTags, links: links)
        }
    }

    /// The `create` payload `createEncryptedNotesBatch` queues: empty plaintext columns,
    /// the encryption fields, `pinned`, and both dates as `toISOString()`.
    static func restoredNotePayload(_ note: PreparedRestore.Note) -> String {
        let object: [String: Any] = [
            "title": "",
            "content": "",
            "pinned": note.pinned,
            "createdAt": WebTimestamp.string(note.createdAt),
            "updatedAt": WebTimestamp.string(note.updatedAt),
            "encrypted_payload": note.encrypted.ciphertext,
            "encryption_iv": note.encrypted.iv,
            "encryption_version": note.encrypted.version,
            "content_hash": note.encrypted.contentHash,
        ]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}
