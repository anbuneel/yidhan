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

/// Realtime, conflict resolves and startup hydration on the engine's queue (milestone
/// 168, session 4).
///
/// Every operation here waits behind the operations queued before it, as a pull and a
/// push do. So a realtime apply never runs inside a pull: a note that arrives by realtime
/// while a pull is on the network is stored after that pull's transaction, and the pull's
/// membership scan, read before the note existed, cannot delete it.
///
/// Nothing in the app calls these yet. 168-5 does, next to where it builds the engine:
/// - On launch, after the store opens: `needsHydration()` true → `hydrate()`, else
///   `fullSync()`. Then `startRealtime(source:links:)`.
/// - On return to the foreground: `startRealtime` again (a stop or the system may have
///   ended it), then `fullSync()`.
/// - Lock, auto-lock and sign-out already end realtime through `stopOnKeyClear`.
/// - `observeRealtime` tells the library to reload, and to offer the conflict screen when
///   an outcome is `.applied(.conflictRecorded)`.
extension SyncEngine {
    // MARK: Realtime

    /// Subscribes to the three streams and applies each event on the engine's queue.
    /// Replaces a subscription already open. Throws when the source or the link reader
    /// is for another user, or the streams could not be opened.
    public func startRealtime(source: any RealtimeSource, links: any NoteLinkReader) async throws {
        guard source.userId == store.userId, links.userId == store.userId else {
            throw LocalNoteDatabase.Failure.transportForAnotherUser
        }
        try store.checkWritable(store.userId)
        let (generation, previous): (Int, (any RealtimeHandle)?) = lock.withLock {
            realtimeGeneration += 1
            realtimeLinks = links
            defer { realtimeSubscription = nil }
            return (realtimeGeneration, realtimeSubscription)
        }
        await previous?.cancel()
        let subscription = try await source.subscribe { [weak self] event in
            self?.receiveRealtime(event, generation: generation)
        }
        let stale: Bool = lock.withLock {
            guard realtimeGeneration == generation else { return true }
            realtimeSubscription = subscription
            return false
        }
        // A stop came while the streams were opening.
        if stale { await subscription.cancel() }
    }

    /// Ends realtime. Events already queued are dropped, and so is any event that
    /// arrives later. `stop()` calls this.
    public func stopRealtime() {
        let subscription: (any RealtimeHandle)? = lock.withLock {
            realtimeGeneration += 1
            realtimeLinks = nil
            defer { realtimeSubscription = nil }
            return realtimeSubscription
        }
        if let subscription { Task { await subscription.cancel() } }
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
        keys: MasterKey,
        keysUserId: LowercaseUUID
    ) async throws -> ConflictResolution {
        let task: Task<ConflictResolution, Error> = lock.withLock {
            let run = EngineRun()
            return enqueueLocked(run) { [self] in
                await waitForUnpause(run)
                if run.isStopped || Task.isCancelled { throw ConflictResolveError.stopped }
                return try store.resolveNoteConflict(noteId: noteId, choice: choice, keys: keys, keysUserId: keysUserId, at: Date())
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
