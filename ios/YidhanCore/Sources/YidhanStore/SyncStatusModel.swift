import Foundation
import Observation
import YidhanCore

/// The library's sync line for the test account's session (`useSyncStatus` and
/// `SyncIndicator` on the web). It exists only beside an open `NoteSyncSession`, which
/// only the configured test account gets, so another account has no line at all.
///
/// It reads the queue again whenever the session says the queue may have changed
/// (`queueRevision`), the network watch changes, the database check changes, or a retry
/// starts or ends. No polling timer: the one timer is the web's one-shot 30-second check
/// for pending work that is not moving.
@MainActor
@Observable
public final class SyncStatusModel {
    public private(set) var line: SyncStatusLine = .hidden
    /// The queue as last read. For tests and the debug self-check.
    public private(set) var queue = SyncQueueStatus()

    @ObservationIgnored private weak var session: NoteSyncSession?
    @ObservationIgnored private var clock = PendingStuckClock()
    @ObservationIgnored private var stuckTask: Task<Void, Never>?
    @ObservationIgnored private var retired = false
    /// The blocked count and reason when this model's retry started. The entries turn
    /// pending at once, so without it the line would vanish while the retry runs.
    @ObservationIgnored private var retryingFrom: SyncQueueStatus?
    @ObservationIgnored private let now: @MainActor () -> Date

    public init(session: NoteSyncSession, now: @escaping @MainActor () -> Date = { Date() }) {
        self.session = session
        self.now = now
        refresh()
        track()
    }

    /// Reads the queue and sets the line. Hidden once the session closed or stopped.
    public func refresh() {
        guard !retired, let session, !session.isClosed, !session.syncStopped,
              let status = try? session.store.syncQueueStatus()
        else {
            hide()
            return
        }
        queue = status
        let stuck = clock.observe(pending: status.pending, at: now())
        scheduleStuckCheck(stuck.recheckAt)
        if session.isRetryingBlocked, let from = retryingFrom, status.blocked < from.blocked {
            line = .blocked(count: from.blocked, reason: BlockedReason.describe(from.blockedError), retry: .retrying)
            return
        }
        line = SyncStatusLine.make(
            status,
            isOnline: !session.networkOffline,
            isStuck: stuck.isStuck,
            isRetrying: session.isRetryingBlocked,
            databaseBehind: session.databaseBehind != nil || session.schemaGate.blocksWrites,
            clientOutdated: session.clientOutdated != nil || session.clientVersionGate.blocksSends
        )
    }

    /// "Retry blocked changes". Does nothing unless the line offers it; a second tap
    /// while one runs does nothing (the session refuses it too).
    @discardableResult
    public func retry() async -> RetryBlockedOutcome {
        guard !retired, let session, !session.isClosed, !session.syncStopped else { return .notStarted(.stopped) }
        guard line.offersRetry else {
            if case .blocked(_, _, .retrying) = line { return .notStarted(.alreadyRunning) }
            if case .blocked(_, _, .offline) = line { return .notStarted(.offline) }
            if case .blocked(_, _, .databaseBehind) = line { return .notStarted(.databaseBehind) }
            if case .blocked(_, _, .clientOutdated) = line { return .notStarted(.clientOutdated) }
            return .notStarted(.nothingBlocked)
        }
        // Shown at once, before anything is awaited, so a second tap finds no control.
        retryingFrom = queue
        if case .blocked(let count, let reason, _) = line { line = .blocked(count: count, reason: reason, retry: .retrying) }
        let outcome = await session.retryBlockedChanges(at: now())
        retryingFrom = nil
        refresh()
        return outcome
    }

    /// The key cleared or the session went: no line, no timer, nothing read again.
    public func retire() {
        retired = true
        hide()
    }

    private func hide() {
        stuckTask?.cancel()
        stuckTask = nil
        clock = PendingStuckClock()
        retryingFrom = nil
        queue = SyncQueueStatus()
        line = .hidden
    }

    private func scheduleStuckCheck(_ at: Date?) {
        stuckTask?.cancel()
        stuckTask = nil
        guard let at else { return }
        let wait = max(at.timeIntervalSince(now()), 0)
        stuckTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    private func track() {
        guard !retired, let session else { return }
        withObservationTracking {
            _ = session.queueRevision
            _ = session.networkOffline
            _ = session.databaseBehind?.applied
            _ = session.clientOutdated?.min
            _ = session.isRetryingBlocked
            _ = session.isClosed
            _ = session.syncStopped
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.retired else { return }
                self.refresh()
                self.track()
            }
        }
    }
}
