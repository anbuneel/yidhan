import Foundation
import GRDB
import YidhanCore

/// A queue operation, as the web's `SyncOperation` names it.
public enum QueueOperation: String, Sendable, CaseIterable {
    case create
    case update
    case delete
    case softDelete = "soft_delete"
    case restore
    case pin
    case addTag = "add_tag"
    case removeTag = "remove_tag"
}

/// A queue entity type, as the web's `EntityType`.
public enum QueueEntityType: String, Sendable, CaseIterable {
    case note
    case tag
    case noteTag
}

/// Queue operations over the `syncQueue` table (milestone 168, session 1).
///
/// Web reference: `queueSyncOperation`, `compactQueueForEntity`, `getPendingSyncQueue`,
/// `removeSyncQueueEntry`, `updateSyncQueueEntry`, `markSyncQueueEntryBlocked` and
/// `retryBlockedSyncEntries` in `src/services/offlineNotes.ts`, and the stale cleanup
/// in `doProcessQueue` in `src/services/syncEngine.ts`.
///
/// Every write here checks `EditingPermission` and the schema gate first
/// (`checkWritable`), and runs in one transaction, so an entry is never half-changed.
/// Outcome writes match on `id` and `clientMutationId`. `id` is AUTOINCREMENT and never
/// reused, so an entry compacted away while it was being sent is not brought back.
extension LocalNoteDatabase {
    /// `MAX_SYNC_RETRIES`.
    public static let maxSyncRetries = 5
    /// `STALE_SYNC_ENTRY_MAX_AGE_MS`.
    public static let staleEntryMaxAgeMilliseconds: Int64 = 24 * 60 * 60 * 1000
    /// `STALE_SYNC_ENTRY_MIN_RETRIES`.
    public static let staleEntryMinRetries = 3
    /// The web's stale-cleanup `lastError`, word for word.
    public static let staleEntryMessage = "Change has been pending for over 24 hours and now needs manual retry."

    // MARK: Enqueue

    /// Adds an entry for a tag, a noteTag link or a note operation other than create
    /// and update, after the web's compaction (`queueSyncOperation`). Returns the new
    /// entry's `clientMutationId`.
    ///
    /// Note creates and updates go through `apply`, which writes the row and its entry
    /// in one transaction; this refuses them with `notQueueable`.
    ///
    /// Stricter than the web: the operation must fit the entity type, ids must be
    /// lowercase UUIDs (a noteTag's is `<noteId>:<tagId>`), and the payload must be a
    /// JSON object.
    @discardableResult
    public func enqueue(
        _ operation: QueueOperation,
        entityType: QueueEntityType,
        entityId: String,
        payload: String,
        at date: Date
    ) throws -> String {
        try checkWritable(userId)
        try Self.validate(operation, entityType: entityType, entityId: entityId, payload: payload)
        let now = Self.milliseconds(date)
        let mutationId = UUID().uuidString.lowercased()
        try queue.write { db in
            try Self.compact(db, operation: operation, entityType: entityType, entityId: entityId)
            try db.execute(
                sql: """
                INSERT INTO syncQueue (
                  clientMutationId, operation, entityType, entityId, payload, createdAt,
                  retryCount, status, lastError, lastAttemptAt, blockedAt, updatedAt
                ) VALUES (?, ?, ?, ?, ?, ?, 0, 'pending', NULL, NULL, NULL, ?)
                """,
                arguments: [mutationId, operation.rawValue, entityType.rawValue, entityId, payload, now, now]
            )
        }
        return mutationId
    }

    static func validate(_ operation: QueueOperation, entityType: QueueEntityType, entityId: String, payload: String) throws {
        switch entityType {
        case .note:
            if operation == .create || operation == .update { throw Failure.notQueueable }
            guard operation != .addTag, operation != .removeTag, isLowercaseUUID(entityId) else { throw Failure.invalidEntry }
        case .tag:
            guard [.create, .update, .delete].contains(operation), isLowercaseUUID(entityId) else { throw Failure.invalidEntry }
        case .noteTag:
            guard operation == .addTag || operation == .removeTag, noteTagParts(entityId) != nil else { throw Failure.invalidEntry }
        }
        guard let data = payload.data(using: .utf8),
              (try? JSONSerialization.jsonObject(with: data)) is [String: Any]
        else { throw Failure.invalidEntry }
    }

    static func isLowercaseUUID(_ value: String) -> Bool {
        LowercaseUUID(value)?.value == value
    }

    /// `<noteId>:<tagId>`, both lowercase UUIDs, as `addTagToNoteOffline` builds it.
    static func noteTagParts(_ entityId: String) -> (noteId: String, tagId: String)? {
        let parts = entityId.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, isLowercaseUUID(parts[0]), isLowercaseUUID(parts[1]) else { return nil }
        return (parts[0], parts[1])
    }

    /// `compactQueueForEntity`, with one difference: blocked entries the new write
    /// supersedes go too. The web keeps them, so "Retry blocked changes" can send an
    /// older trash after a restore, an older pin after an unpin, or an older rename after
    /// a newer one, and the server ends on the state the reader replaced. Here the newer
    /// entry carries the reader's latest state; if it fails the same way, it blocks and
    /// shows. A blocked `create` is never superseded: no set below names it.
    static func compact(_ db: Database, operation: QueueOperation, entityType: QueueEntityType, entityId: String) throws {
        let doomed: [String]
        switch operation {
        case .update: doomed = ["update"]
        case .pin: doomed = ["pin"]
        case .delete: doomed = QueueOperation.allCases.filter { $0 != .create }.map(\.rawValue)
        case .softDelete, .restore: doomed = ["soft_delete", "restore"]
        case .addTag, .removeTag: doomed = entityType == .noteTag ? ["add_tag", "remove_tag"] : []
        case .create: doomed = []
        }
        guard !doomed.isEmpty else { return }
        let marks = databaseQuestionMarks(count: doomed.count)
        try db.execute(
            sql: "DELETE FROM syncQueue WHERE entityType = ? AND entityId = ? AND operation IN (\(marks))",
            arguments: StatementArguments([entityType.rawValue, entityId] + doomed)
        )
    }

    // MARK: Reading the queue

    /// `getPendingSyncQueue`: pending entries, creates first, then note and tag entries,
    /// then noteTag links, each oldest first.
    public func pendingQueue() throws -> [QueueEntryRow] {
        try queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT * FROM syncQueue WHERE status = 'pending'
                ORDER BY
                  CASE WHEN operation = 'create' THEN 0 WHEN entityType <> 'noteTag' THEN 1 ELSE 2 END,
                  createdAt, id
                """).map(QueueEntryRow.init(row:))
        }
    }

    /// Entries held while their note's conflict is open (168-4), as a SQL condition on
    /// `syncQueue`: every write of its words, and, for a note another device deleted,
    /// every write and every link write. No such write may go out before the user
    /// chooses: it would replace the other device's words, or put back a note another
    /// device deleted. A held entry is not sent, not retried and not blocked; it stays
    /// exactly as it is. Resolving the conflict replaces or removes it.
    ///
    /// A pin, a trash and a restore touch no words, so they go, as on the web and on
    /// Android, and the note stays in conflict (`DECISIONS.md`, 2026-12-26).
    static let heldForConflictCondition = """
        ((entityType = 'note' AND operation NOT IN ('pin', 'soft_delete', 'restore') AND entityId IN (SELECT noteId FROM noteConflicts))
          OR (entityType = 'note' AND entityId IN (SELECT noteId FROM noteConflicts WHERE serverDeleted = 1))
          OR (entityType = 'noteTag' AND substr(entityId, 1, 36) IN (SELECT noteId FROM noteConflicts WHERE serverDeleted = 1)))
        """

    /// The pending entries a drain may send, in `pendingQueue` order, and how many are
    /// held for an open conflict.
    public func drainableQueue() throws -> (ready: [QueueEntryRow], heldForConflict: Int) {
        try queue.read { db in
            let ready = try Row.fetchAll(db, sql: """
                SELECT * FROM syncQueue WHERE status = 'pending' AND NOT \(Self.heldForConflictCondition)
                ORDER BY
                  CASE WHEN operation = 'create' THEN 0 WHEN entityType <> 'noteTag' THEN 1 ELSE 2 END,
                  createdAt, id
                """).map(QueueEntryRow.init(row:))
            let held = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM syncQueue WHERE status = 'pending' AND \(Self.heldForConflictCondition)") ?? 0
            return (ready, held)
        }
    }

    /// `getSyncQueueCounts`.
    public func queueCounts() throws -> (pending: Int, blocked: Int) {
        try queue.read { db in
            let pending = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM syncQueue WHERE status = 'pending'") ?? 0
            let blocked = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM syncQueue WHERE status = 'blocked'") ?? 0
            return (pending, blocked)
        }
    }

    // MARK: Recovery

    /// The stale cleanup at the top of `doProcessQueue`: a pending entry made more than
    /// 24 hours ago, with 3 or more retries, that is not a create, becomes blocked. Its
    /// retry count is kept. A create is never blocked by this rule: dropping or
    /// stalling it could lose a note the server has never seen.
    @discardableResult
    public func blockStaleEntries(at date: Date) throws -> Int {
        try checkWritable(userId)
        let now = Self.milliseconds(date)
        let cutoff = now - Self.staleEntryMaxAgeMilliseconds
        return try queue.write { db in
            try db.execute(
                sql: """
                UPDATE syncQueue SET
                  status = 'blocked', lastError = ?, lastAttemptAt = ?, blockedAt = ?, updatedAt = ?
                WHERE status = 'pending' AND createdAt < ? AND retryCount >= ? AND operation <> 'create'
                  AND NOT \(Self.heldForConflictCondition)
                """,
                arguments: [Self.staleEntryMessage, now, now, now, cutoff, Self.staleEntryMinRetries]
            )
            return db.changesCount
        }
    }

    /// `retryBlockedSyncEntries`: every blocked entry back to pending with no retries,
    /// for the "Retry blocked changes" action. Returns how many. Only the status, the
    /// retry count and the error columns change; the payload never does.
    ///
    /// Stricter than the web, which has no held entries: an entry of a note whose
    /// conflict is open stays exactly as it is, blocked or not. Resolving the conflict
    /// replaces or removes it.
    @discardableResult
    public func retryBlockedEntries(at date: Date) throws -> Int {
        try checkWritable(userId)
        let now = Self.milliseconds(date)
        return try queue.write { db in
            try db.execute(
                sql: """
                UPDATE syncQueue SET
                  status = 'pending', retryCount = 0, lastError = NULL, lastAttemptAt = NULL,
                  blockedAt = NULL, updatedAt = ?
                WHERE status = 'blocked' AND NOT \(Self.heldForConflictCondition)
                """,
                arguments: [now]
            )
            return db.changesCount
        }
    }

    // MARK: Recording a send

    /// What happened to an entry after a send.
    public enum RecordedOutcome: Equatable, Sendable {
        /// Removed from the queue: sent, or a duplicate noteTag link the server has.
        case done
        /// Removed from the queue: the transport raised a conflict, which keeps both
        /// versions elsewhere.
        case conflict
        /// Still pending. The retry count is raised, unless the server never answered.
        case willRetry(retryCount: Int)
        /// Blocked: retries ran out or the failure will not clear on its own.
        case blocked(retryCount: Int)
        /// Not recorded: the send was cancelled. The entry is as it was.
        case untouched
    }

    /// Records one send's outcome in one transaction (`processQueuedEntryAndPersist`).
    /// A sent `add_tag` also marks its link row synced.
    func recordOutcome(_ outcome: SyncSendOutcome, for entry: QueueEntryRow, at date: Date) throws -> RecordedOutcome {
        try checkWritable(userId)
        let now = Self.milliseconds(date)
        let decision = Self.decide(outcome, for: entry)
        if decision == .untouched { return .untouched }
        try queue.write { db in
            try beforeRecordingOutcome?(entry)
            switch decision {
            case .done, .conflict:
                try db.execute(
                    sql: "DELETE FROM syncQueue WHERE id = ? AND clientMutationId = ?",
                    arguments: [entry.id, entry.clientMutationId]
                )
                if decision == .done { try Self.markLinkSynced(db, sentBy: entry, at: now) }
            case .willRetry(let count):
                try Self.updateEntry(db, entry, status: "pending", retryCount: count, lastError: Self.errorText(outcome), now: now, blocked: false)
            case .blocked(let count):
                try Self.updateEntry(db, entry, status: "blocked", retryCount: count, lastError: Self.errorText(outcome), now: now, blocked: true)
            case .untouched:
                break
            }
        }
        return decision
    }

    /// `markNoteTagSynced`: the server has the link this `add_tag` sent, so its row here
    /// is synced. A link removed since is not put back, and one with a newer entry still
    /// queued, blocked or not, stays as it is. Call after the sent entry is deleted.
    private static func markLinkSynced(_ db: Database, sentBy entry: QueueEntryRow, at now: Int64) throws {
        guard entry.entityType == QueueEntityType.noteTag.rawValue,
              entry.operation == QueueOperation.addTag.rawValue,
              let link = noteTagParts(entry.entityId)
        else { return }
        try db.execute(
            sql: """
            UPDATE noteTags SET syncStatus = 'synced', lastSyncedAt = ?
            WHERE noteId = ? AND tagId = ?
              AND NOT EXISTS (SELECT 1 FROM syncQueue WHERE entityType = 'noteTag' AND entityId = ?)
            """,
            arguments: [now, link.noteId, link.tagId, entry.entityId]
        )
    }

    /// The exception path of `processQueuedEntryAndPersist`: recording the outcome
    /// failed, so count a retry against the entry (or block it at the limit). If this
    /// fails too, the entry stays as it was and is sent again next time.
    func recordFailedRecording(for entry: QueueEntryRow, error: Error, at date: Date) throws -> RecordedOutcome {
        try checkWritable(userId)
        let now = Self.milliseconds(date)
        let count = entry.retryCount + 1
        let blocked = count >= Self.maxSyncRetries
        try queue.write { db in
            try beforeRecordingOutcome?(entry)
            try Self.updateEntry(db, entry, status: blocked ? "blocked" : "pending", retryCount: count, lastError: String(describing: error), now: now, blocked: blocked)
        }
        return blocked ? .blocked(retryCount: count) : .willRetry(retryCount: count)
    }

    static func decide(_ outcome: SyncSendOutcome, for entry: QueueEntryRow) -> RecordedOutcome {
        switch outcome {
        case .processed:
            return .done
        case .conflict:
            return .conflict
        case .failed(let failure):
            if failure.isCancellation { return .untouched }
            // `processNoteTagOperation`: a link the server already has is done.
            if entry.entityType == QueueEntityType.noteTag.rawValue,
               entry.operation == QueueOperation.addTag.rawValue,
               failure.code == "23505" {
                return .done
            }
            let count = entry.retryCount + (failure.isUnanswered ? 0 : 1)
            if failure.isRetryable && count < maxSyncRetries {
                return .willRetry(retryCount: count)
            }
            return .blocked(retryCount: count)
        }
    }

    private static func errorText(_ outcome: SyncSendOutcome) -> String? {
        if case .failed(let failure) = outcome { return failure.lastErrorText }
        return nil
    }

    private static func updateEntry(
        _ db: Database,
        _ entry: QueueEntryRow,
        status: String,
        retryCount: Int,
        lastError: String?,
        now: Int64,
        blocked: Bool
    ) throws {
        try db.execute(
            sql: """
            UPDATE syncQueue SET
              status = ?, retryCount = ?, lastError = ?, lastAttemptAt = ?, blockedAt = ?, updatedAt = ?
            WHERE id = ? AND clientMutationId = ?
            """,
            arguments: [status, retryCount, lastError, now, blocked ? now : nil, now, entry.id, entry.clientMutationId]
        )
    }
}
