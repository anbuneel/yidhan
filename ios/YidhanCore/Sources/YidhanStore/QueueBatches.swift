import Foundation

/// How the drain splits the pending queue (milestone 168, session 1).
///
/// Web reference: `buildQueueBatches` and `SYNC_BATCH_CONCURRENCY_LIMIT` in
/// `src/services/syncEngine.ts`.
public enum QueueBatches {
    /// `SYNC_BATCH_CONCURRENCY_LIMIT`: entries of one batch sent at once.
    public static let concurrencyLimit = 6

    /// `buildQueueBatches`. A batch ends when the next entry crosses between note or tag
    /// entries and noteTag links, and when the same `entityType:entityId` appears again.
    /// A noteTag link needs its note and tag on the server first, so it never shares a
    /// batch with them; two writes to one entity never run at once. Order is kept.
    public static func build(_ queue: [QueueEntryRow]) -> [[QueueEntryRow]] {
        var batches: [[QueueEntryRow]] = []
        var current: [QueueEntryRow] = []
        var currentIsNoteTag: Bool?
        var currentKeys = Set<String>()

        for entry in queue {
            let isNoteTag = entry.entityType == QueueEntityType.noteTag.rawValue
            let key = entry.entityKey
            if !current.isEmpty, currentIsNoteTag != isNoteTag || currentKeys.contains(key) {
                batches.append(current)
                current = []
                currentKeys.removeAll()
            }
            current.append(entry)
            currentIsNoteTag = isNoteTag
            currentKeys.insert(key)
        }
        if !current.isEmpty { batches.append(current) }
        return batches
    }

    /// Splits the queue into entries to send now and entries waiting out a retry delay.
    ///
    /// iOS only; the web has no backoff. An entry in its delay is held, and so is every
    /// later entry that touches the same note or tag: a later write to that entity, or a
    /// noteTag link whose note or tag is held. So holding one entry never sends a
    /// later one out of order. `nextAttemptAt` is the earliest time a held entry is due.
    public static func splitForRetryDelay(
        _ queue: [QueueEntryRow],
        now: Int64,
        policy: RetryPolicy,
        unanswered: [String: Int] = [:]
    ) -> (ready: [QueueEntryRow], held: [QueueEntryRow], nextAttemptAt: Int64?) {
        var ready: [QueueEntryRow] = []
        var held: [QueueEntryRow] = []
        var heldKeys = Set<String>()
        var nextAttemptAt: Int64?

        for entry in queue {
            var touched = [entry.entityKey]
            if entry.entityType == QueueEntityType.noteTag.rawValue,
               let parts = LocalNoteDatabase.noteTagParts(entry.entityId) {
                touched.append("note:\(parts.noteId)")
                touched.append("tag:\(parts.tagId)")
            }
            let due = policy.earliestNextAttempt(for: entry, now: now, unanswered: unanswered[entry.clientMutationId] ?? 0)
            let waiting = due.map { $0 > now } ?? false
            if waiting || touched.contains(where: heldKeys.contains) {
                held.append(entry)
                heldKeys.insert(entry.entityKey)
                if waiting, let due { nextAttemptAt = min(nextAttemptAt ?? due, due) }
            } else {
                ready.append(entry)
            }
        }
        return (ready, held, nextAttemptAt)
    }
}

/// The delay between retries of one entry. iOS only: the web retries on every queue
/// run. Doubles from `baseMilliseconds` after each failure, up to `maxMilliseconds`.
/// With the standard policy and 5 retries before a block: 5, 10, 20 and 40 seconds.
public struct RetryPolicy: Equatable, Sendable {
    public let baseMilliseconds: Int64
    public let maxMilliseconds: Int64

    public init(baseMilliseconds: Int64, maxMilliseconds: Int64) {
        self.baseMilliseconds = baseMilliseconds
        self.maxMilliseconds = maxMilliseconds
    }

    public static let standard = RetryPolicy(baseMilliseconds: 5_000, maxMilliseconds: 300_000)
    /// No delay. Tests that are not about the delay use it.
    public static let immediate = RetryPolicy(baseMilliseconds: 0, maxMilliseconds: 0)

    public func delay(afterRetries retryCount: Int) -> Int64 {
        guard retryCount > 0, baseMilliseconds > 0 else { return 0 }
        let shift = min(retryCount - 1, 30)
        let (scaled, overflow) = baseMilliseconds.multipliedReportingOverflow(by: Int64(1) << shift)
        return overflow ? maxMilliseconds : min(scaled, maxMilliseconds)
    }

    /// The wait after a request that got no answer, `unanswered` times in a row. It grows
    /// the same way and stops at a minute, the web's own sync timer: no answer does not
    /// use up a try, so this wait can go on for as long as the connection is bad.
    public func delay(afterRetries retryCount: Int, unanswered: Int) -> Int64 {
        guard unanswered > 0 else { return delay(afterRetries: retryCount) }
        return max(delay(afterRetries: retryCount), min(delay(afterRetries: retryCount + unanswered), Self.maxUnansweredMilliseconds))
    }

    static let maxUnansweredMilliseconds: Int64 = 60_000

    /// When `entry` may be sent again, or nil when it has never failed. A last attempt
    /// in the future (the clock moved back) does not hold the entry.
    ///
    /// `unanswered` is how often in a row the server did not answer it. Those are not
    /// tries, but they lengthen the wait, or a dead connection would be asked for ever
    /// without a pause.
    public func earliestNextAttempt(for entry: QueueEntryRow, now: Int64, unanswered: Int = 0) -> Int64? {
        guard entry.retryCount + unanswered > 0, let last = entry.lastAttemptAt, last <= now else { return nil }
        return last + delay(afterRetries: entry.retryCount, unanswered: unanswered)
    }
}
