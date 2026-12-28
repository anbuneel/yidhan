import Foundation
import YidhanCore

/// What one `fullSync` did (`FullSyncResult` in `syncEngine.ts`).
public struct FullSyncResult: Equatable, Sendable {
    public enum PushSkipped: Equatable, Sendable {
        /// `pauseSync` was called during the pull.
        case paused
        /// A stop (lock, auto-lock, sign-out) ended the run.
        case stopped
        /// This build is below `min_ios_version`; pull succeeded and push was skipped.
        case clientOutdated
    }

    /// Nil when a stop came before the pull started.
    public var pull: PullResult?
    /// Nil when the push did not run.
    public var push: DrainResult?
    public var pushSkipped: PushSkipped?

    public init() {}

    /// A stop ended the run somewhere.
    public var stopped: Bool {
        pushSkipped == .stopped || pull?.stopped == true || push?.stopped == true
    }
}

/// Runs pulls and pushes for one store, one at a time (milestone 168, session 3).
///
/// A port of `fullSync`, `pullRemoteChanges`, `processQueue`, `pauseSync` and
/// `resumeSync` in `src/services/syncEngine.ts`. The web's per-user Web Lock is the
/// engine's own queue: every operation waits for the one before it, so a push from
/// `processQueue` cannot run between a full sync's pull and its push.
///
/// - `fullSync` pulls, then pushes, under one hold of that queue. Two calls at once
///   share one run.
/// - `pauseSync` makes new runs wait. A full sync whose pull is in flight finishes the
///   pull and skips the push. `resumeSync` releases the waiting runs and starts
///   nothing itself.
/// - `stop()` (lock, auto-lock, sign-out, through `stopOnKeyClear`) stops every run that
///   exists: a pull stops between pages or before its transaction and applies nothing;
///   a push stops as `SyncDrain.stop()` does. A later call starts fresh.
///
/// Nothing in the app starts a sync yet. 168-5 builds the engine next to
/// `SessionFactory.makeSession`, where the store is opened and the vault key is held,
/// watches the key holder with `stopOnKeyClear`, and calls `fullSync` on launch, on
/// return to the foreground and when the network comes back.
public final class SyncEngine: @unchecked Sendable {
    public let store: LocalNoteDatabase
    let puller: SyncPuller
    let drain: SyncDrain

    let lock = NSLock()
    /// The last operation queued. Each new one waits for it.
    var tail: Task<Void, Never>?
    private var currentFullSync: (run: EngineRun, task: Task<FullSyncResult, Error>)?
    var runs: [ObjectIdentifier: EngineRun] = [:]
    private var paused = false
    private var pauseWaiters: [CheckedContinuation<Void, Never>] = []
    /// Tests use this to act between a full sync's pull and its push.
    var afterPull: (@Sendable () -> Void)?

    // Realtime (168-4, `SyncEngine+Realtime.swift`). Guarded by `lock`.
    /// Bumped by every start and stop. An event from an older generation is dropped.
    var realtimeGeneration = 0
    var realtimeSubscription: (any RealtimeHandle)?
    /// The last realtime start or stop. Each waits for the one before, so a cancel never
    /// removes channels a later subscribe opened (the channel names are fixed).
    var realtimeTail: Task<Void, Never>?
    var realtimeLinks: (any NoteLinkReader)?
    var realtimeObserver: (@Sendable (RealtimeEvent, RealtimeOutcome) -> Void)?
    /// Tests use this to act right after a start stored its streams, before it returns.
    var afterRealtimeStored: (@Sendable () -> Void)?
    /// Tests use this to act right after a start, a stop or an end report took its
    /// generation and its place on the realtime chain.
    var afterRealtimeNumbered: (@Sendable (RealtimeStep) -> Void)?
    /// Told when open streams stopped without a cancel (`observeRealtimeEnded`).
    var realtimeEndedObserver: (@Sendable (Int) -> Void)?

    public enum BuildError: Error, Equatable {
        /// The puller and the drain work on different stores.
        case storesDiffer
    }

    public init(puller: SyncPuller, drain: SyncDrain) throws {
        guard puller.store === drain.store else { throw BuildError.storesDiffer }
        store = puller.store
        self.puller = puller
        self.drain = drain
    }

    // MARK: Operations

    /// Pull, then push. Joins the full sync already queued or running, if any.
    public func fullSync() async throws -> FullSyncResult {
        let task: Task<FullSyncResult, Error> = lock.withLock {
            if let currentFullSync { return currentFullSync.task }
            let run = EngineRun()
            let task = enqueueLocked(run) { [self] in
                defer { lock.withLock { if currentFullSync?.run === run { currentFullSync = nil } } }
                return try await performFullSync(run)
            }
            currentFullSync = (run, task)
            return task
        }
        return try await task.value
    }

    /// A pull on its own.
    public func pullRemoteChanges() async throws -> PullResult {
        let task: Task<PullResult, Error> = lock.withLock {
            let run = EngineRun()
            return enqueueLocked(run) { [self] in
                await waitForUnpause(run)
                if run.isStopped {
                    var result = PullResult()
                    result.stopped = true
                    return result
                }
                return try await puller.pull(stopped: { run.isStopped })
            }
        }
        return try await task.value
    }

    /// A push on its own.
    public func processQueue() async throws -> DrainResult {
        let task: Task<DrainResult, Error> = lock.withLock {
            let run = EngineRun()
            return enqueueLocked(run) { [self] in
                await waitForUnpause(run)
                return try await push(run)
            }
        }
        return try await task.value
    }

    private func performFullSync(_ run: EngineRun) async throws -> FullSyncResult {
        var result = FullSyncResult()
        await waitForUnpause(run)
        if run.isStopped {
            result.pushSkipped = .stopped
            return result
        }
        let pull = try await puller.pull(stopped: { run.isStopped })
        result.pull = pull
        afterPull?()
        if run.isStopped || pull.stopped {
            result.pushSkipped = .stopped
            return result
        }
        if lock.withLock({ paused }) {
            result.pushSkipped = .paused
            return result
        }
        if drain.clientVersionGate.blocksSends {
            result.pushSkipped = .clientOutdated
            return result
        }
        result.push = try await push(run)
        return result
    }

    private func push(_ run: EngineRun) async throws -> DrainResult {
        run.setOnStop { [drain] in drain.stop() }
        if run.isStopped {
            var result = DrainResult()
            result.stopped = true
            return result
        }
        return try await drain.drain(stopWhen: { run.isStopped })
    }

    /// Queues `operation` behind every operation queued before it. Call with `lock` held.
    func enqueueLocked<T: Sendable>(_ run: EngineRun, _ operation: @escaping @Sendable () async throws -> T) -> Task<T, Error> {
        runs[ObjectIdentifier(run)] = run
        let previous = tail
        let task = Task<T, Error> { [self] in
            defer { lock.withLock { _ = runs.removeValue(forKey: ObjectIdentifier(run)) } }
            await previous?.value
            return try await operation()
        }
        run.setCancel { task.cancel() }
        tail = Task { _ = try? await task.value }
        return task
    }

    // MARK: Pause and stop

    /// `pauseSync`: runs not yet started wait; a full sync mid-pull skips its push.
    public func pauseSync() {
        lock.withLock { paused = true }
    }

    /// `resumeSync`: waiting runs go ahead. Starts nothing itself.
    public func resumeSync() {
        let waiters: [CheckedContinuation<Void, Never>] = lock.withLock {
            paused = false
            defer { pauseWaiters = [] }
            return pauseWaiters
        }
        waiters.forEach { $0.resume() }
    }

    public var isPaused: Bool { lock.withLock { paused } }

    /// Stops every queued or running operation. Nothing is half-applied. Each run's
    /// task is cancelled, so a request in flight ends now, not when its answer comes,
    /// and the next call starts a fresh run instead of joining the stopped one.
    public func stop() {
        let (stopped, waiters): ([EngineRun], [CheckedContinuation<Void, Never>]) = lock.withLock {
            let all = Array(runs.values)
            all.forEach { $0.stop() }
            currentFullSync = nil
            defer { pauseWaiters = [] }
            return (all, pauseWaiters)
        }
        stopped.forEach {
            $0.runOnStop()
            $0.cancel()
        }
        waiters.forEach { $0.resume() }
        drain.stop()
        stopRealtime()
    }

    /// Stops the engine before the vault key is wiped: lock, auto-lock and sign-out all
    /// end in `VaultKeyHolder.clear()`. Call `cancel()` on the result to stop watching.
    @MainActor
    public func stopOnKeyClear(_ holder: VaultKeyHolder) -> KeyClearObservation {
        holder.observeWillClear { [weak self] in self?.stop() }
    }

    /// Whether an operation is queued or running (`isSyncInProgress`).
    public var isSyncInProgress: Bool { lock.withLock { !runs.isEmpty } }

    func waitForUnpause(_ run: EngineRun) async {
        while lock.withLock({ paused && !run.isStopped }) {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let goNow: Bool = lock.withLock {
                    if !paused || run.isStopped { return true }
                    pauseWaiters.append(continuation)
                    return false
                }
                if goNow { continuation.resume() }
            }
        }
    }
}

/// One operation's stop flag.
final class EngineRun: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var onStop: (@Sendable () -> Void)?
    private var cancelTask: (@Sendable () -> Void)?

    var isStopped: Bool { lock.withLock { stopped } }

    func setCancel(_ action: @escaping @Sendable () -> Void) { lock.withLock { cancelTask = action } }

    func cancel() {
        let action = lock.withLock { cancelTask }
        action?()
    }

    func stop() { lock.withLock { stopped = true } }

    /// Runs `action` when the run stops, or now if it already has.
    func setOnStop(_ action: @escaping @Sendable () -> Void) {
        let runNow: Bool = lock.withLock {
            onStop = action
            return stopped
        }
        if runNow { action() }
    }

    func runOnStop() {
        let action = lock.withLock { onStop }
        action?()
    }
}
