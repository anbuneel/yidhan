import Foundation

/// Plain words for a blocked queue entry's recorded error (`describeSyncFailure` in
/// `src/utils/syncErrorMessages.ts`).
///
/// The entry's `lastError` keeps the raw text, for diagnosis. The reader only ever sees
/// one of the fixed sentences below: never the raw text, which can carry a server's
/// words, a table name, or a note or tag id. The web also logs the raw text to the
/// console; iOS logs nothing.
public enum BlockedReason {
    public static let unknown = "This change could not be saved yet."
    public static let waitingForRelated = "Waiting for a related note to finish syncing."
    public static let serverRefused = "The server refused this change. It needs attention from the app owner."
    public static let missingEncryption = "This note is missing its encryption details, so it cannot be saved."
    public static let predatesEncryption = "This note predates the encryption upgrade and needs to be re-saved."
    /// The web adds "It will be retried." A blocked entry is not retried by itself, so
    /// iOS leaves that out.
    public static let notConfirmed = "The server accepted this change but did not confirm it."
    /// iOS only: a tag create waits on this device's own blocked rename or delete of the
    /// tag that holds its name (172-1). "Retry blocked changes" sends both, in order.
    public static let waitingForTag = "Waiting for another blocked change to a tag on this device."

    /// Every sentence `describe` can return.
    public static let all: Set<String> = [
        unknown, waitingForRelated, serverRefused, missingEncryption, predatesEncryption, notConfirmed, waitingForTag,
    ]

    /// The sentence for a recorded error, or nil when nothing was recorded. The raw text
    /// picks a sentence; it is never part of one.
    public static func describe(_ raw: String?) -> String? {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if raw.contains("waits: this device's") { return waitingForTag }
        if raw.contains("[23503]") || raw.contains("foreign key") { return waitingForRelated }
        if raw.contains("[42501]") || raw.contains("[23502]") || raw.contains("row-level security") || raw.contains("violates not-null") {
            return serverRefused
        }
        if raw.contains("chk_notes_e2ee_only") || raw.contains("chk_note_shares_e2ee_only") { return missingEncryption }
        if raw.lowercased().contains("plaintext") { return predatesEncryption }
        if raw.contains("did not appear on the server") { return notConfirmed }
        return unknown
    }
}

/// The queue, as the library's sync line needs it. Entries held for an open conflict
/// (168-4) are counted apart: they are neither pending nor blocked here.
public struct SyncQueueStatus: Equatable, Sendable {
    /// Pending entries a drain may send.
    public var pending: Int
    /// Blocked entries a retry may send again.
    public var blocked: Int
    /// Entries of a note whose conflict is open, whatever their status.
    public var heldForConflict: Int
    /// The raw `lastError` of the most recently blocked entry. Never shown as it is.
    public var blockedError: String?

    public init(pending: Int = 0, blocked: Int = 0, heldForConflict: Int = 0, blockedError: String? = nil) {
        self.pending = pending
        self.blocked = blocked
        self.heldForConflict = heldForConflict
        self.blockedError = blockedError
    }
}

/// The web's 30-second rule for pending work that is not moving (`useSyncStatus`): the
/// queue has held pending work without a break for 30 seconds. The clock starts when
/// pending work is first seen and stops when the queue has none.
public struct PendingStuckClock: Equatable, Sendable {
    /// `STUCK_THRESHOLD_MS`.
    public static let threshold: TimeInterval = 30
    public private(set) var pendingSince: Date?

    public init() {}

    /// Whether pending work is stuck now, and when to look again if it is not stuck yet.
    public mutating func observe(pending: Int, at now: Date) -> (isStuck: Bool, recheckAt: Date?) {
        guard pending > 0 else {
            pendingSince = nil
            return (false, nil)
        }
        let since = pendingSince ?? now
        pendingSince = since
        let due = since.addingTimeInterval(Self.threshold)
        return now >= due ? (true, nil) : (false, due)
    }
}

/// The library's sync line (`SyncIndicator.tsx`). Nothing is shown when all is well; the
/// line never says "synced".
public enum SyncStatusLine: Equatable, Sendable {
    case hidden
    case blocked(count: Int, reason: String?, retry: RetryControl)
    case offline
    case pending(count: Int)

    /// What the blocked line offers.
    public enum RetryControl: Equatable, Sendable {
        /// "Retry blocked changes".
        case available
        /// A retry runs. The control is shown, disabled.
        case retrying
        /// No network: no control, "Reconnect to retry".
        case offline
        /// The server database is behind: no control, and the line says why.
        case databaseBehind
        /// This build is below `min_ios_version`: no control, and the line says why.
        case clientOutdated
    }

    /// The web's order: blocked first, then offline, then pending that is stuck. Held
    /// entries show nothing here; their notes carry the conflict marker.
    public static func make(
        _ queue: SyncQueueStatus,
        isOnline: Bool,
        isStuck: Bool,
        isRetrying: Bool,
        databaseBehind: Bool,
        clientOutdated: Bool = false
    ) -> SyncStatusLine {
        if queue.blocked > 0 {
            let retry: RetryControl
            if databaseBehind {
                retry = .databaseBehind
            } else if clientOutdated {
                retry = .clientOutdated
            } else if isRetrying {
                retry = .retrying
            } else if !isOnline {
                retry = .offline
            } else {
                retry = .available
            }
            return .blocked(count: queue.blocked, reason: BlockedReason.describe(queue.blockedError), retry: retry)
        }
        if !isOnline { return .offline }
        if isStuck, queue.pending > 0 { return .pending(count: queue.pending) }
        return .hidden
    }

    /// The words on the line.
    public var text: String? {
        switch self {
        case .hidden: return nil
        case .blocked(let count, let reason, _):
            return reason.map { "\(Self.changes(count)) blocked: \($0)" } ?? "\(Self.changes(count)) blocked and awaiting retry"
        case .offline: return SyncStatusCopy.offline
        case .pending(let count): return "\(count) pending"
        }
    }

    /// What VoiceOver reads, as the web's `aria-label`.
    public var accessibilityLabel: String? {
        switch self {
        case .hidden: return nil
        case .blocked: return text
        case .offline: return SyncStatusCopy.offlineLabel
        case .pending(let count): return "\(Self.changes(count)) pending sync"
        }
    }

    /// The retry control's title, when one is shown.
    public var retryTitle: String? {
        guard case .blocked(_, _, let retry) = self else { return nil }
        switch retry {
        case .available: return SyncStatusCopy.retry
        case .retrying: return SyncStatusCopy.retrying
        case .offline, .databaseBehind, .clientOutdated: return nil
        }
    }

    /// True only when a tap may start a retry.
    public var offersRetry: Bool {
        if case .blocked(_, _, .available) = self { return true }
        return false
    }

    /// The small words in place of the control.
    public var caption: String? {
        guard case .blocked(_, _, let retry) = self else { return nil }
        switch retry {
        case .offline: return SyncStatusCopy.reconnect
        case .databaseBehind: return SyncStatusCopy.waitsForDatabase
        case .clientOutdated: return SyncStatusCopy.waitsForUpdate
        case .available, .retrying: return nil
        }
    }

    static func changes(_ count: Int) -> String {
        "\(count) change\(count == 1 ? "" : "s")"
    }
}

/// The sync line's fixed words, the web's where it has them.
public enum SyncStatusCopy {
    public static let offline = "Offline"
    public static let offlineLabel = "Offline - changes saved locally"
    public static let retry = "Retry blocked changes"
    public static let retrying = "Retrying..."
    public static let reconnect = "Reconnect to retry"
    /// iOS only. The web shows its database notice and still offers the retry, which
    /// then sends nothing.
    public static let waitsForDatabase = "Retry waits for the database update."
    public static let waitsForUpdate = "Update Yidhan to retry."
}
