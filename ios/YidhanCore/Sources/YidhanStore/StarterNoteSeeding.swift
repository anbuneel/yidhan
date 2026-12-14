import Foundation
import GRDB
import YidhanCore

extension LocalNoteDatabase {
    /// Writes a new account's starter notes (`createStarterNotes` in `PassphraseSetup.tsx`):
    /// each note row with its `create`, and a `pin` for a pinned one, as a create then
    /// `toggleNotePinOffline` would queue them. All in one transaction, so a lock or a
    /// crash leaves all of them or none.
    ///
    /// Refused like every write (`checkWritable`: the editing switch, the user, the
    /// schema gate). Writes nothing and returns false when the store already holds a
    /// note or a queued entry: starter notes are for an empty account only.
    @discardableResult
    public func seedStarterNotes(_ notes: [StarterNotes.Write]) throws -> Bool {
        try checkWritable(userId)
        for note in notes { try checkWritable(note.write.userId) }
        return try queue.write { db in
            let held = try Int.fetchOne(db, sql: "SELECT (SELECT COUNT(*) FROM notes) + (SELECT COUNT(*) FROM syncQueue)") ?? 0
            guard held == 0 else { return false }
            for note in notes {
                guard note.write.isNewNote else { throw Failure.noteMissing }
                try applyRow(db, note.write)
                guard note.pinned else { continue }
                let now = Self.milliseconds(note.write.savedAt)
                try db.execute(sql: "UPDATE notes SET pinned = 1 WHERE id = ?", arguments: [note.write.noteId.value])
                try Self.insertQueueEntry(
                    db, operation: QueueOperation.pin.rawValue, entityType: QueueEntityType.note.rawValue,
                    entityId: note.write.noteId.value, payload: #"{"pinned":true}"#, at: now
                )
            }
            return true
        }
    }
}

extension NoteSyncHost {
    /// Writes the starter notes into `userId`'s open sync, after account setup on this
    /// device. False, with nothing written, when no sync is open for `userId`: for every
    /// account but the configured test account while `EditingPermission` says so.
    @discardableResult
    public func seedStarterNotes(userId: LowercaseUUID, keys: MasterKey) -> Bool {
        guard let session, session.userId == userId, !session.isClosed, !session.syncStopped else { return false }
        guard let writes = try? StarterNotes.writes(userId: userId, keys: keys, keysUserId: session.userId, now: Date()) else { return false }
        return (try? session.applyLocalChange({ try $0.seedStarterNotes(writes) }, changed: { $0 })) ?? false
    }

    /// Whether this device writes notes for `userId`: the editing switch.
    public func writesNotes(for userId: LowercaseUUID) -> Bool {
        EditingPermission.allowsEditing(userId: userId, testAccount: testAccount)
    }
}
