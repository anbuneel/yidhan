import Foundation
import GRDB
import YidhanCore

/// The hydration record's status (`HydrationMetaRecord.status` in `offlineDb.ts`).
public enum HydrationStatus: String, Sendable {
    case never
    case inProgress = "in_progress"
    case complete
}

/// The hydration record, the store side (milestone 168, session 4).
///
/// Web reference: `needsHydration`, `getHydrationMeta` and `setHydrationMeta` in
/// `src/services/offlineNotes.ts`. The merge itself is the full pull
/// (`SyncEngine.hydrate`): it keeps every row with unsynced work, as the web's merge does,
/// and is stricter about deletions (see `SyncPuller`).
extension LocalNoteDatabase {
    /// `OFFLINE_CACHE_SCHEMA_VERSION` for iOS. Raise it when stored rows must be read
    /// from the server again; a record with another value needs hydration.
    public static let hydrationCacheVersion = 1

    /// `needsHydration`: false while any write is queued (pending or blocked), so no
    /// recovery path runs over queued work; otherwise true when there is no record, the
    /// record has another cache version, or it is not `complete`.
    public func needsHydration() throws -> Bool {
        try queue.read { db in
            if try Self.hasQueuedWork(db) { return false }
            guard let row = try Row.fetchOne(db, sql: "SELECT status, cacheVersion FROM hydration WHERE id = 1") else { return true }
            let version: Int = row["cacheVersion"]
            let status: String = row["status"]
            return version != Self.hydrationCacheVersion || status != HydrationStatus.complete.rawValue
        }
    }

    /// The stored hydration status, if any.
    public func hydrationStatus() throws -> (status: HydrationStatus, lastHydratedAt: Int64?)? {
        try queue.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT status, lastHydratedAt FROM hydration WHERE id = 1"),
                  let status = HydrationStatus(rawValue: row["status"])
            else { return nil }
            return (status, row["lastHydratedAt"])
        }
    }

    /// Whether any write is queued, pending or blocked (`hasQueuedSyncWork`).
    public func hasQueuedWork() throws -> Bool {
        try queue.read { try Self.hasQueuedWork($0) }
    }

    /// `setHydrationMeta`. `lastHydratedAt` nil keeps the stored one.
    func setHydration(_ status: HydrationStatus, lastHydratedAt: Int64? = nil, at date: Date) throws {
        try checkWritable(userId)
        let now = Self.milliseconds(date)
        try queue.write { db in
            let kept = try Int64.fetchOne(db, sql: "SELECT lastHydratedAt FROM hydration WHERE id = 1")
            try db.execute(
                sql: "INSERT OR REPLACE INTO hydration (id, status, lastHydratedAt, cacheVersion, updatedAt) VALUES (1, ?, ?, ?, ?)",
                arguments: [status.rawValue, lastHydratedAt ?? kept, Self.hydrationCacheVersion, now]
            )
        }
    }

    private static func hasQueuedWork(_ db: Database) throws -> Bool {
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM syncQueue") ?? 0 > 0
    }
}
