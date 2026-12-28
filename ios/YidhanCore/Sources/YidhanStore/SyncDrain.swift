import Foundation
import YidhanCore

/// What a transport says about one sent entry.
public enum SyncSendOutcome: Equatable, Sendable {
    /// The server has the change.
    case processed
    /// The transport found a conflict and kept both versions. The entry is removed, as
    /// on the web.
    case conflict
    case failed(SyncFailure)
}

/// Sends one queue entry to the server. The real one is `ServerSyncTransport` (168-2);
/// the drain tests use a fake.
///
/// A send must be safe to repeat. The drain removes an entry only after its send
/// returns, so a crash, a lock or a lost answer in between sends it again next time.
/// That is why creates check first whether the row exists, and updates filter on the
/// server's `updated_at`.
public protocol SyncTransport: Sendable {
    /// The user this transport writes as. The drain refuses a transport for another
    /// user than its store's.
    var userId: LowercaseUUID { get }
    func send(_ entry: QueueEntryRow) async -> SyncSendOutcome
}

/// What one drain did, as the web's `SyncResult`, plus what iOS adds.
public struct DrainResult: Equatable, Sendable {
    public var processed = 0
    /// Failed and will retry.
    public var failed = 0
    public var blocked = 0
    public var conflicts = 0
    /// Waiting out a retry delay, or behind an entry that is.
    public var held = 0
    /// Not sent because the note's conflict is open (`drainableQueue`). Each is as it
    /// was: no request, no retry, no error.
    public var heldForConflict = 0
    /// Not sent or not recorded because the drain stopped. Each is as it was.
    public var untouched = 0
    /// True when a stop (lock, auto-lock, sign-out) ended the drain early.
    public var stopped = false
    /// True when the server refused the session (`SyncFailure.sessionEnded`). The drain
    /// stops there; the entry is as it was. The caller goes back to sign-in (168-5).
    public var sessionEnded = false
    /// Earliest time, in milliseconds since 1970, a held or retrying entry is due.
    public var nextAttemptAt: Int64?
    /// `lastError` of each failure, in the order recorded.
    public var errors: [String] = []

    public init() {}
}

/// Drains the sync queue through a transport (`processQueue` and `doProcessQueue` in
/// `src/services/syncEngine.ts`). Nothing in the app starts it yet.
///
/// A run: check `EditingPermission` and the schema gate; block stale entries; read the
/// pending queue in order; hold entries in their retry delay; build batches; send the
/// batches one after another, up to 6 entries of a batch at once; record each outcome
/// right after its send, in one transaction.
///
/// `stop()` ends the current run cleanly. No new send starts. A send in flight is
/// cancelled through its task; if it still returns an answer, that answer is recorded,
/// and if it returns a cancellation, the entry is left as it was. No entry is ever
/// half-marked: each outcome is one statement in one transaction. The drain reads
/// only ciphertext and decrypts nothing.
///
/// Two calls to `drain()` at once share one run, so no entry is sent twice.
public final class SyncDrain: @unchecked Sendable {
    public let store: LocalNoteDatabase
    public let clientVersionGate: ClientVersionGate
    private let transport: any SyncTransport
    private let policy: RetryPolicy
    private let concurrencyLimit: Int
    private let now: @Sendable () -> Date

    private let lock = NSLock()
    private var current: (run: DrainRun, task: Task<DrainResult, Error>)?
    /// How often in a row each entry got no answer, by `clientMutationId`. Only for the
    /// wait before the next send. In memory: after a launch, one try goes at once.
    private var unanswered: [String: Int] = [:]

    public init(
        store: LocalNoteDatabase,
        transport: any SyncTransport,
        clientVersionGate: ClientVersionGate = ClientVersionGate(),
        policy: RetryPolicy = .standard,
        concurrencyLimit: Int = QueueBatches.concurrencyLimit,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.clientVersionGate = clientVersionGate
        self.transport = transport
        self.policy = policy
        self.concurrencyLimit = max(1, concurrencyLimit)
        self.now = now
    }

    /// Runs one drain, or joins the one already running.
    public func drain() async throws -> DrainResult {
        try await drain(stopWhen: nil)
    }

    /// Runs one drain that also stops when `stopWhen` returns true, read wherever the
    /// drain checks for a stop (168-3: `SyncEngine` passes its run's stop flag, so a stop
    /// that lands just before the drain starts still stops it). A call that joins a
    /// running drain does not add its condition to that run.
    public func drain(stopWhen: (@Sendable () -> Bool)?) async throws -> DrainResult {
        let task: Task<DrainResult, Error> = lock.withLock {
            if let current { return current.task }
            let run = DrainRun(external: stopWhen)
            let task = Task { [self] in
                defer { finish(run) }
                return try await perform(run)
            }
            current = (run, task)
            return task
        }
        return try await task.value
    }

    /// Stops the running drain, if any. A later `drain()` starts a fresh run.
    public func stop() {
        let running = lock.withLock { current }
        running?.run.stop()
        running?.task.cancel()
    }

    /// The connection is back: what got no answer may go now, without the rest of its wait.
    public func connectionReturned() {
        lock.withLock { unanswered = [:] }
    }

    private func unansweredCount(_ entry: QueueEntryRow) -> Int {
        lock.withLock { unanswered[entry.clientMutationId] ?? 0 }
    }

    private func note(_ outcome: SyncSendOutcome, for entry: QueueEntryRow) {
        guard case .failed(let failure) = outcome else {
            lock.withLock { unanswered[entry.clientMutationId] = nil }
            return
        }
        if failure.isCancellation { return }
        lock.withLock {
            unanswered[entry.clientMutationId] = failure.isUnanswered ? (unanswered[entry.clientMutationId] ?? 0) + 1 : nil
        }
    }

    /// Stops the drain before the vault key is wiped: lock, auto-lock and sign-out all
    /// end in `VaultKeyHolder.clear()`. Call `cancel()` on the result to stop watching.
    @MainActor
    public func stopOnKeyClear(_ holder: VaultKeyHolder) -> KeyClearObservation {
        holder.observeWillClear { [weak self] in self?.stop() }
    }

    private func finish(_ run: DrainRun) {
        lock.withLock {
            if current?.run === run { current = nil }
        }
    }

    private func perform(_ run: DrainRun) async throws -> DrainResult {
        try store.checkWritable(store.userId)
        guard transport.userId == store.userId else {
            throw LocalNoteDatabase.Failure.transportForAnotherUser
        }

        var result = DrainResult()
        if run.isStopped || clientVersionGate.blocksSends {
            result.stopped = true
            return result
        }

        result.blocked += try store.blockStaleEntries(at: now())

        let drainable = try store.drainableQueue()
        let pending = drainable.ready
        result.heldForConflict = drainable.heldForConflict
        let split = QueueBatches.splitForRetryDelay(pending, now: LocalNoteDatabase.milliseconds(now()), policy: policy, unanswered: lock.withLock { unanswered })
        result.held = split.held.count
        result.nextAttemptAt = split.nextAttemptAt

        let batches = QueueBatches.build(split.ready)
        for (index, batch) in batches.enumerated() {
            if run.isStopped || Task.isCancelled {
                result.stopped = true
                result.untouched += batches[index...].reduce(0) { $0 + $1.count }
                break
            }
            let recorded = await send(batch, run: run)
            for (entry, outcome) in recorded {
                tally(outcome, entry: entry, into: &result)
            }
            if run.isStopped || Task.isCancelled { result.stopped = true }
        }
        result.sessionEnded = run.sessionEnded
        return result
    }

    /// Sends one batch, at most `concurrencyLimit` entries at once. Each worker checks
    /// for a stop before it starts an entry. Returns each entry's recorded outcome.
    private func send(_ batch: [QueueEntryRow], run: DrainRun) async -> [(QueueEntryRow, Recorded)] {
        await withTaskGroup(of: (QueueEntryRow, Recorded).self) { group in
            var next = 0
            var inFlight = 0
            var out: [(QueueEntryRow, Recorded)] = []

            while true {
                while inFlight < concurrencyLimit, next < batch.count, !run.isStopped, !Task.isCancelled {
                    let entry = batch[next]
                    next += 1
                    inFlight += 1
                    group.addTask { [self] in (entry, await sendAndRecord(entry, run: run)) }
                }
                guard let finished = await group.next() else { break }
                inFlight -= 1
                out.append(finished)
            }
            // Entries never started because the drain stopped.
            for entry in batch[next...] { out.append((entry, .notStarted)) }
            return out
        }
    }

    private enum Recorded {
        case outcome(LocalNoteDatabase.RecordedOutcome, error: String?)
        case notStarted
        /// The outcome could not be recorded, and neither could a retry. The entry is as
        /// it was and is sent again next time.
        case unrecorded(String)
    }

    private func sendAndRecord(_ entry: QueueEntryRow, run: DrainRun) async -> Recorded {
        // Check again right before the send: the schema answer, the client version gate
        // or the account may have changed since the run started. A refusal stops the run
        // and sends nothing.
        if clientVersionGate.blocksSends {
            run.stop()
            return .notStarted
        }
        do {
            try store.checkWritable(store.userId)
        } catch {
            run.stop()
            return .notStarted
        }
        if run.isStopped || Task.isCancelled { return .notStarted }
        let outcome = await transport.send(entry)
        if case .failed(let failure) = outcome, failure == .sessionEnded {
            run.endSession()
        }
        note(outcome, for: entry)
        let errorText: String?
        if case .failed(let failure) = outcome { errorText = failure.lastErrorText } else { errorText = nil }
        do {
            return .outcome(try store.recordOutcome(outcome, for: entry, at: now()), error: errorText)
        } catch let refusal as LocalNoteDatabase.Failure {
            // Permission or the schema gate changed during the drain. Write nothing more.
            run.stop()
            return .unrecorded(String(describing: refusal))
        } catch {
            do {
                return .outcome(try store.recordFailedRecording(for: entry, error: error, at: now()), error: String(describing: error))
            } catch {
                return .unrecorded(String(describing: error))
            }
        }
    }

    private func tally(_ recorded: Recorded, entry: QueueEntryRow, into result: inout DrainResult) {
        switch recorded {
        case .notStarted:
            result.untouched += 1
        case .unrecorded(let error):
            result.untouched += 1
            result.errors.append(error)
        case .outcome(let outcome, let error):
            switch outcome {
            case .done: result.processed += 1
            case .conflict: result.conflicts += 1
            case .untouched: result.untouched += 1
            case .willRetry(let count):
                result.failed += 1
                let due = LocalNoteDatabase.milliseconds(now()) + policy.delay(afterRetries: count, unanswered: unansweredCount(entry))
                result.nextAttemptAt = min(result.nextAttemptAt ?? due, due)
            case .blocked:
                result.blocked += 1
            }
            if let error, outcome != .untouched, outcome != .done { result.errors.append(error) }
        }
    }
}

/// One drain run's stop flag.
private final class DrainRun: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private let external: (@Sendable () -> Bool)?

    init(external: (@Sendable () -> Bool)? = nil) {
        self.external = external
    }

    private var ended = false

    var isStopped: Bool { lock.withLock { stopped } || external?() == true }
    var sessionEnded: Bool { lock.withLock { ended } }
    func stop() { lock.withLock { stopped = true } }
    /// The server refused the session: nothing more can be sent.
    func endSession() {
        lock.withLock {
            ended = true
            stopped = true
        }
    }
}
