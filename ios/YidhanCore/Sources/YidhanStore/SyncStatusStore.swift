import Foundation
import GRDB
import YidhanCore

/// The queue as the library's sync line reads it ("Retry blocked changes").
///
/// Web reference: `getSyncQueueSnapshot` in `src/services/offlineNotes.ts`. One read,
/// so the count and the reason never disagree.
extension LocalNoteDatabase {
    /// Pending and blocked entries, less those held for an open conflict, and the raw
    /// `lastError` of the most recently blocked one, as the web picks it. A read only:
    /// it writes nothing and checks no permission, and only an open store (the test
    /// account's) can answer it.
    public func syncQueueStatus() throws -> SyncQueueStatus {
        try queue.read { db in
            let held = Self.heldForConflictCondition
            let pending = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM syncQueue WHERE status = 'pending' AND NOT \(held)") ?? 0
            let blocked = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM syncQueue WHERE status = 'blocked' AND NOT \(held)") ?? 0
            let heldCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM syncQueue WHERE \(held)") ?? 0
            let error = try String.fetchOne(db, sql: """
                SELECT lastError FROM syncQueue WHERE status = 'blocked' AND NOT \(held)
                ORDER BY COALESCE(blockedAt, 0) DESC, id DESC LIMIT 1
                """)
            return SyncQueueStatus(pending: pending, blocked: blocked, heldForConflict: heldCount, blockedError: error)
        }
    }
}
