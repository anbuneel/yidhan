import Foundation
import YidhanCore

/// What "Retry blocked changes" did.
public enum RetryBlockedOutcome: Equatable, Sendable {
    /// Nothing was changed and nothing was sent.
    case notStarted(RetryBlockedRefusal)
    /// `retried` entries went back to pending and one push ran. `blockedAgain` is the
    /// blocked count after it.
    case sent(retried: Int, blockedAgain: Int)
    /// The entries went back to pending, then a lock, auto-lock or sign-out stopped the
    /// push. Whatever was not sent stays pending and goes with the next sync.
    case stopped(retried: Int)
}

public enum RetryBlockedRefusal: Equatable, Sendable {
    /// Locked, signing out, or the session closed.
    case stopped
    /// A retry already runs: a second tap does nothing.
    case alreadyRunning
    /// The network watch says offline, as the web's `navigator.onLine`.
    case offline
    /// The server database is behind this build: no write may run.
    case databaseBehind
    /// This build is below `schema_version.min_ios_version`: no send may run.
    case clientOutdated
    /// Nothing is blocked (held-for-conflict entries do not count).
    case nothingBlocked
    /// The store refused the write.
    case refused
}

/// "Retry blocked changes" (`handleRetryBlockedChanges` in `src/hooks/useSyncActions.ts`).
///
/// Every blocked entry not held for a conflict goes back to pending with no retries
/// (`retryBlockedEntries`), then one push sends the queue in its order, with its batch
/// barriers. Nothing is reset while a sync runs: the retry waits for it first, so no
/// entry goes back to pending while another write for the same note or tag is in
/// flight, and no blocked entry is sent beside a drain that already read the queue.
/// A blocked entry a newer write superseded is already gone (`compact`). Nothing is
/// discarded and no payload is edited. An entry that fails
/// again is recorded again, by the drain's usual rules, and the line shows the new
/// count and reason.
///
/// The web runs a full sync after the retry; iOS runs one push, which is all a retry
/// needs. The next foreground or network return runs the full sync anyway.
extension NoteSyncSession {
    public func retryBlockedChanges(at date: Date = Date()) async -> RetryBlockedOutcome {
        guard !isClosed, !syncStopped else { return .notStarted(.stopped) }
        guard !isRetryingBlocked else { return .notStarted(.alreadyRunning) }
        guard !networkOffline else { return .notStarted(.offline) }
        guard databaseBehind == nil, !schemaGate.blocksWrites else { return .notStarted(.databaseBehind) }
        guard clientOutdated == nil, !clientVersionGate.blocksSends else { return .notStarted(.clientOutdated) }

        isRetryingBlocked = true
        defer {
            isRetryingBlocked = false
            queueChanged()
        }
        // Wait out a running sync. Then ask again: a lock, the network, the schema or
        // the client version answer may have changed while it ran.
        await settle()
        guard !isClosed, !syncStopped else { return .notStarted(.stopped) }
        guard !networkOffline else { return .notStarted(.offline) }
        guard databaseBehind == nil, !schemaGate.blocksWrites else { return .notStarted(.databaseBehind) }
        guard clientOutdated == nil, !clientVersionGate.blocksSends else { return .notStarted(.clientOutdated) }
        guard ((try? store.syncQueueStatus().blocked) ?? 0) > 0 else { return .notStarted(.nothingBlocked) }
        guard await clientVersionAllowsSends() else { return .notStarted(.clientOutdated) }
        let retried: Int
        do {
            retried = try store.retryBlockedEntries(at: date)
        } catch LocalNoteDatabase.Failure.databaseBehind {
            return .notStarted(.databaseBehind)
        } catch {
            return .notStarted(.refused)
        }
        guard retried > 0 else { return .notStarted(.nothingBlocked) }
        queueChanged()
        requestPush()
        await settle()
        guard !isClosed, !syncStopped else { return .stopped(retried: retried) }
        let blocked = (try? store.syncQueueStatus().blocked) ?? 0
        return .sent(retried: retried, blockedAgain: blocked)
    }
}
