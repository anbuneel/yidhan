import Foundation
import YidhanCore

/// What the engine did with one realtime event.
public enum RealtimeOutcome: Equatable, Sendable {
    case applied(RealtimeApplied)
    /// The row failed a check. Nothing was applied.
    case refused(RealtimeRefusal)
    /// The store refused the write (`EditingPermission`, the schema gate) or a read
    /// failed. Nothing was applied; the next pull catches up.
    case failed(String)
    /// A stop or a pause-and-stop came first. Nothing was applied.
    case stopped
}

/// What `hydrate()` did.
public enum HydrationOutcome: Equatable, Sendable {
    /// Writes are queued, so nothing was read or changed, as on the web.
    case skippedQueuedWork
    /// Every read finished and was applied. The record reads `complete`.
    case complete(PullResult)
    /// A read failed, so the pull applied only what it could. The record reads `never`,
    /// and the next launch hydrates again.
    case incomplete(PullResult)
    /// A stop came first. The record reads `never`.
    case stopped
}

/// Which realtime call took a generation. For the test hook `afterRealtimeNumbered`.
enum RealtimeStep: Sendable {
    case start, stop, ended
}

/// Realtime, conflict resolves and startup hydration on the engine's queue (milestone
/// 168, session 4).
///
/// Every operation here waits behind the operations queued before it, as a pull and a
/// push do. So a realtime apply never runs inside a pull: a note that arrives by realtime
/// while a pull is on the network is stored after that pull's transaction, and the pull's
/// membership scan, read before the note existed, cannot delete it.
///
/// Nothing in the app calls these yet. 168-5 does, next to where it builds the engine:
/// - On launch, after the store opens: `syncHydratingWhenDue()`, then
///   `startRealtime(source:links:)`.
/// - On return to the foreground: `startRealtime` again (a stop or the system may have
///   ended it), then `syncHydratingWhenDue()`.
/// - Lock, auto-lock and sign-out already end realtime through `stopOnKeyClear`.
/// - `observeRealtime` tells the library to reload, and to offer the conflict screen when
///   an outcome is `.applied(.conflictRecorded)`.
extension SyncEngine {
    // MARK: Realtime

    /// Subscribes to the three streams and applies each event on the engine's queue.
    /// Replaces a subscription already open. Throws when the source or the link reader
    /// is for another user, or the streams could not be opened.
    ///
    /// Starts and stops run one at a time, in the order called: a start waits until the
    /// cancel before it has finished, so a lock and a quick unlock cannot lose the new
    /// subscription. Of two overlapping starts, the later one wins.
    ///
    /// Returns the generation of these streams: an end report names it
    /// (`observeRealtimeEnded`), and `isRealtimeOpen(_:)` asks whether they are still open.
    @discardableResult
    public func startRealtime(source: any RealtimeSource, links: any NoteLinkReader) async throws -> Int {
        guard source.userId == store.userId, links.userId == store.userId else {
            throw LocalNoteDatabase.Failure.transportForAnotherUser
        }
        try store.checkWritable(store.userId)
        // The generation and the place on the chain are taken in one lock hold. Taken
        // apart, an earlier start could queue behind a later one and cancel its streams.
        let (generation, work): (Int, Task<Void, Error>) = lock.withLock {
            realtimeGeneration += 1
            realtimeLinks = links
            let generation = realtimeGeneration
            return (generation, serialRealtimeLocked { [self] in
                let previous: (any RealtimeHandle)? = lock.withLock {
                    defer { realtimeSubscription = nil }
                    return realtimeSubscription
                }
                await previous?.cancel()
                // A later start or a stop came first: it owns realtime now.
                guard lock.withLock({ realtimeGeneration == generation }) else { return }
                let subscription = try await source.subscribe({ [weak self] event in
                    self?.receiveRealtime(event, generation: generation)
                }, onEnded: { [weak self] in
                    self?.realtimeEnded(generation: generation)
                })
                let stale: Bool = lock.withLock {
                    guard realtimeGeneration == generation else { return true }
                    realtimeSubscription = subscription
                    return false
                }
                // A stop came while the streams were opening.
                if stale {
                    await subscription.cancel()
                } else {
                    let hook = lock.withLock { afterRealtimeStored }
                    hook?()
                }
            })
        }
        realtimeNumbered(.start)
        try await work.value
        return generation
    }

    /// Whether the streams of `generation` are open and still the current ones.
    public func isRealtimeOpen(_ generation: Int) -> Bool {
        lock.withLock { realtimeGeneration == generation && realtimeSubscription != nil }
    }

    /// Ends realtime. Events already queued are dropped, and so is any event that
    /// arrives later. `stop()` calls this. The streams close in order with any start.
    public func stopRealtime() {
        // One lock hold, as in `startRealtime`: a start called after this stop queues
        // after its cancel. The channel names are fixed, so a cancel that ran after a
        // later subscribe would close the new streams.
        lock.withLock {
            realtimeGeneration += 1
            realtimeLinks = nil
            let subscription = realtimeSubscription
            realtimeSubscription = nil
            _ = serialRealtimeLocked { await subscription?.cancel() }
        }
        realtimeNumbered(.stop)
    }

    /// Called when open streams stop on their own: the server closed a channel, or it
    /// failed. Not called for a stop or a replacing start. The session tries again.
    /// The observer is given the generation of the streams that ended. It may be told
    /// late, after a newer start, so it checks the generation against its own.
    public func observeRealtimeEnded(_ observer: (@Sendable (Int) -> Void)?) {
        lock.withLock { realtimeEndedObserver = observer }
    }

    /// The streams of `generation` stopped without a cancel. When they are still the
    /// current ones, they are dropped as a stop drops them, and the observer is told.
    /// Streams a later start or a stop replaced are ignored.
    private func realtimeEnded(generation: Int) {
        let observer: (@Sendable (Int) -> Void)?? = lock.withLock {
            guard realtimeGeneration == generation else { return nil }
            // A start still opening these streams sees the new generation and cancels them.
            realtimeGeneration += 1
            realtimeLinks = nil
            let subscription = realtimeSubscription
            realtimeSubscription = nil
            // Queued in the same hold, as a stop is, so a later start runs after it.
            _ = serialRealtimeLocked { await subscription?.cancel() }
            return .some(realtimeEndedObserver)
        }
        guard let observer else { return }
        realtimeNumbered(.ended)
        observer?(generation)
    }

    private func realtimeNumbered(_ step: RealtimeStep) {
        let hook = lock.withLock { afterRealtimeNumbered }
        hook?(step)
    }

    /// Waits until every start and stop called so far has finished. For tests.
    func realtimeSettled() async {
        while true {
            let tail = lock.withLock { realtimeTail }
            await tail?.value
            if lock.withLock({ realtimeTail == tail }) { return }
        }
    }

    /// Puts `body` on the realtime chain, after every start and stop queued before it.
    /// The caller holds `lock`, and takes its generation in the same hold.
    private func serialRealtimeLocked(_ body: @escaping @Sendable () async throws -> Void) -> Task<Void, Error> {
        let prior = realtimeTail
        let operation = Task {
            await prior?.value
            try await body()
        }
        realtimeTail = Task { _ = await operation.result }
        return operation
    }

    /// Whether streams are open.
    public var isRealtimeActive: Bool { lock.withLock { realtimeSubscription != nil } }

    /// Called with every event's outcome, after it is applied. The library reloads here.
    public func observeRealtime(_ observer: (@Sendable (RealtimeEvent, RealtimeOutcome) -> Void)?) {
        lock.withLock { realtimeObserver = observer }
    }

    /// Applies one event on the queue, as `startRealtime`'s streams do. For the debug
    /// screen and tests; the app uses `startRealtime`.
    @discardableResult
    public func applyRealtime(_ event: RealtimeEvent) async -> RealtimeOutcome {
        let generation = lock.withLock { realtimeGeneration }
        return await queueRealtime(event, generation: generation).value
    }

    private func receiveRealtime(_ event: RealtimeEvent, generation: Int) {
        guard lock.withLock({ realtimeGeneration == generation }) else { return }
        _ = queueRealtime(event, generation: generation)
    }

    private func queueRealtime(_ event: RealtimeEvent, generation: Int) -> Task<RealtimeOutcome, Never> {
        let task: Task<RealtimeOutcome, Error> = lock.withLock {
            let run = EngineRun()
            return enqueueLocked(run) { [self] in
                await waitForUnpause(run)
                let current = lock.withLock { realtimeGeneration == generation }
                let outcome: RealtimeOutcome
                if run.isStopped || !current || Task.isCancelled {
                    outcome = .stopped
                } else {
                    outcome = await apply(event, run: run, generation: generation)
                }
                let observer = lock.withLock { realtimeObserver }
                observer?(event, outcome)
                return outcome
            }
        }
        return Task { (try? await task.value) ?? .stopped }
    }

    private func apply(_ event: RealtimeEvent, run: EngineRun, generation: Int) async -> RealtimeOutcome {
        do {
            switch event {
            case .noteUpserted(let row):
                return .applied(try store.applyRealtimeNote(row))
            case .noteDeleted(let id):
                return .applied(try store.applyRealtimeNoteDelete(id: id, at: Date()))
            case .tagUpserted(let row, let owner):
                return .applied(try store.applyRealtimeTag(row, owner: owner))
            case .tagDeleted(let id):
                return .applied(try store.applyRealtimeTagDelete(id: id))
            case .noteTagsChanged(let noteId):
                // A link event can outrun the note it belongs to. Skip it before any
                // read; the next pull's full reconcile picks it up.
                guard try store.holdsNote(id: noteId) else { return .applied(.notHeld) }
                guard let links = lock.withLock({ realtimeLinks }) else { return .stopped }
                var rows: [ServerNoteTagRow] = []
                while true {
                    let page = try await links.noteTagsPage(forNote: noteId, afterTagId: rows.last?.tagId, limit: SyncPuller.defaultPageSize)
                    rows += page
                    if page.count < SyncPuller.defaultPageSize { break }
                }
                // A stop while the read was on the network applies nothing.
                if run.isStopped || Task.isCancelled || lock.withLock({ realtimeGeneration != generation }) { return .stopped }
                return .applied(try store.applyRealtimeNoteLinks(noteId: noteId, links: rows, at: Date()))
            }
        } catch let refusal as RealtimeRefusal {
            return .refused(refusal)
        } catch is CancellationError {
            return .stopped
        } catch let failure as SyncFailure where failure.isCancellation {
            return .stopped
        } catch {
            return .failed(String(describing: error))
        }
    }

    // MARK: Conflicts

    /// Resolves a conflict on the queue, after any pull or push queued before it
    /// (`LocalNoteDatabase.resolveNoteConflict`). The next push sends what it queued.
    @discardableResult
    public func resolveConflict(
        noteId: LowercaseUUID,
        choice: NoteConflictChoice,
        expected: NoteConflictToken,
        keys: MasterKey,
        keysUserId: LowercaseUUID
    ) async throws -> ConflictResolution {
        let task: Task<ConflictResolution, Error> = lock.withLock {
            let run = EngineRun()
            return enqueueLocked(run) { [self] in
                await waitForUnpause(run)
                if run.isStopped || Task.isCancelled { throw ConflictResolveError.stopped }
                return try store.resolveNoteConflict(noteId: noteId, choice: choice, expected: expected, keys: keys, keysUserId: keysUserId, at: Date())
            }
        }
        return try await task.value
    }

    // MARK: Hydration

    /// `hydrateFromServer`, on the queue: skipped while any write is queued; otherwise
    /// the pull cursors are reset and a full pull runs, which keeps every row with
    /// unsynced work and deletes only synced rows the server no longer has. The record
    /// reads `complete` only when every read finished.
    @discardableResult
    public func hydrate() async throws -> HydrationOutcome {
        let task: Task<HydrationOutcome, Error> = lock.withLock {
            let run = EngineRun()
            return enqueueLocked(run) { [self] in
                await waitForUnpause(run)
                if run.isStopped { return .stopped }
                if try store.hasQueuedWork() { return .skippedQueuedWork }
                try store.setHydration(.inProgress, at: Date())
                let pull: PullResult
                do {
                    try store.invalidatePullCursors()
                    pull = try await puller.pull(stopped: { run.isStopped })
                } catch {
                    try? store.setHydration(.never, at: Date())
                    throw error
                }
                if pull.stopped || run.isStopped {
                    try? store.setHydration(.never, at: Date())
                    return .stopped
                }
                guard pull.errors.isEmpty else {
                    try store.setHydration(.never, at: Date())
                    return .incomplete(pull)
                }
                let now = Date()
                try store.setHydration(.complete, lastHydratedAt: LocalNoteDatabase.milliseconds(now), at: now)
                return .complete(pull)
            }
        }
        return try await task.value
    }

    /// What `syncHydratingWhenDue` ran.
    public struct DueSyncOutcome: Equatable, Sendable {
        /// Set when hydration was due and tried, before or after the sync.
        public var hydration: HydrationOutcome?
        public var sync: FullSyncResult?
    }

    /// The call for launch and for every return to the foreground. Hydration is skipped
    /// while any write is queued, pending or blocked, as on the web (`hasQueuedSyncWork`
    /// counts both, and the web tries again on the next load). So this runs a full sync,
    /// which drains the queue, and hydrates as soon as hydration is due and the queue is
    /// empty: before the sync when it already is, otherwise right after the sync that
    /// emptied it. A store that was skipped is hydrated on the next call that finds the
    /// queue empty, not only on a cold launch.
    public func syncHydratingWhenDue() async throws -> DueSyncOutcome {
        var outcome = DueSyncOutcome()
        if try store.needsHydration() {
            outcome.hydration = try await hydrate()
        }
        outcome.sync = try await fullSync()
        if outcome.hydration == nil, try store.needsHydration() {
            outcome.hydration = try await hydrate()
        }
        return outcome
    }

    // MARK: Waiting

    /// Waits until nothing is queued or running. For tests and the debug screen.
    public func settle() async {
        while true {
            let (tail, idle): (Task<Void, Never>?, Bool) = lock.withLock { (self.tail, runs.isEmpty) }
            if idle { return }
            await tail?.value
        }
    }
}
