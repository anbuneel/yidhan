import Foundation
import Observation
import YidhanCore

// What the phone does when live updates fail (2026-12-14).
//
// Two timers, both foreground only, both owned by `NoteSyncSession`:
// - A timed pull. The web runs a full sync every 60 seconds as a net under realtime
//   (`useSyncEngine.ts`, "Periodic sync"), and skips a tick while a sync runs. The phone
//   does the same, but only in the foreground, online, unlocked, with the sync running
//   and the database not behind.
// - A subscribe retry. A failed subscribe, or live streams that stopped on their own,
//   are tried again after a wait that doubles from `subscribeFirstRetry` up to
//   `subscribeMaxRetry`, under the same conditions.
//
// Both go through the session's own entry points (`requestFullSync`, and the subscribe
// at the end of a full sync), so the schema guard, the one-sync-at-a-time rule and the
// queue rules hold. Nothing here sends a request.

/// A clock for the session's timers. The app uses `TaskSyncClock`; tests use a fake
/// they move by hand, so no test sleeps for the real interval.
@MainActor
public protocol SyncClock: AnyObject {
    /// Runs `body` once after `delay`, on the main actor, unless cancelled first.
    func after(_ delay: Duration, _ body: @escaping @MainActor () -> Void) -> any SyncClockTimer
}

@MainActor
public protocol SyncClockTimer: AnyObject {
    func cancel()
}

/// `Task.sleep` on the main actor.
@MainActor
public final class TaskSyncClock: SyncClock {
    public init() {}

    public func after(_ delay: Duration, _ body: @escaping @MainActor () -> Void) -> any SyncClockTimer {
        Timer(task: Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            body()
        })
    }

    private final class Timer: SyncClockTimer {
        let task: Task<Void, Never>
        init(task: Task<Void, Never>) { self.task = task }
        func cancel() { task.cancel() }
    }
}

/// The timed pull's interval and the subscribe retry's waits.
public struct LiveUpdatesPolicy: Equatable, Sendable {
    /// Between two timed pulls. The web's 60 seconds.
    public var pullInterval: Duration
    /// The wait after the first failed subscribe. Each further failure doubles it.
    public var subscribeFirstRetry: Duration
    /// The longest wait between two subscribe attempts.
    public var subscribeMaxRetry: Duration
    /// How long streams must stay open before the waits start again from the shortest.
    /// Streams that end sooner count as one more failure, so a server that closes each
    /// channel right after the join is not asked again every 2 seconds.
    public var stableAfter: Duration

    public init(pullInterval: Duration, subscribeFirstRetry: Duration, subscribeMaxRetry: Duration, stableAfter: Duration? = nil) {
        self.pullInterval = pullInterval
        self.subscribeFirstRetry = subscribeFirstRetry
        self.subscribeMaxRetry = subscribeMaxRetry
        self.stableAfter = stableAfter ?? subscribeMaxRetry * 2
    }

    /// Stable after 120 seconds: twice the longest wait.
    public static let standard = LiveUpdatesPolicy(pullInterval: .seconds(60), subscribeFirstRetry: .seconds(2), subscribeMaxRetry: .seconds(60))

    /// The wait before the next subscribe, after `failures` failed in a row (1 or more):
    /// 2, 4, 8, 16, 32, then 60 seconds each time.
    public func subscribeDelay(afterFailures failures: Int) -> Duration {
        var delay = subscribeFirstRetry
        for _ in 1..<max(failures, 1) {
            delay *= 2
            if delay >= subscribeMaxRetry { return subscribeMaxRetry }
        }
        return min(delay, subscribeMaxRetry)
    }
}

/// The two timers and the "live updates are off" state. The session tells it what
/// happened; it never decides on its own whether the session may run. `isActive` is the
/// session's answer: foreground, online, unlocked, sync running, database not behind.
@MainActor
@Observable
final class LiveUpdatesFallback {
    /// Live updates were wanted and are not running: the last subscribe failed, or the
    /// streams stopped on their own, and no subscribe has worked since.
    private(set) var liveUpdatesOff = false
    /// Subscribes that failed in a row, and streams that ended before they were stable.
    /// Reset once streams have stayed open for `stableAfter`.
    private(set) var subscribeFailures = 0

    @ObservationIgnored private let clock: any SyncClock
    @ObservationIgnored let policy: LiveUpdatesPolicy
    @ObservationIgnored private var pullTimer: (any SyncClockTimer)?
    @ObservationIgnored private var subscribeTimer: (any SyncClockTimer)?
    /// Runs while open streams are not yet stable.
    @ObservationIgnored private var stableTimer: (any SyncClockTimer)?
    /// The end of the current streams was already counted. One end can be reported twice:
    /// by the engine, and by the subscribe that finds its streams gone on return.
    @ObservationIgnored private var endCounted = false
    /// The current streams stayed open for `stableAfter`.
    @ObservationIgnored private var streamsStable = false
    /// The engine's generation of the streams the last subscribe opened, while they are
    /// open. Nil while a subscribe is on its way and after the streams ended. An end
    /// report about other streams is dropped (`liveEnded(streams:)`).
    @ObservationIgnored private(set) var openStreams: Int?
    /// Whether a failure may be tried again. A refused session or a refusal is not.
    @ObservationIgnored private var mayRetrySubscribe = false
    @ObservationIgnored var isActive: @MainActor () -> Bool = { false }
    @ObservationIgnored var onTimedPull: @MainActor () -> Void = {}
    @ObservationIgnored var onRetrySubscribe: @MainActor () -> Void = {}
    /// The last subscribe the retry timer started. For tests and the debug self-check.
    @ObservationIgnored var retryTask: Task<Void, Never>?

    init(clock: any SyncClock, policy: LiveUpdatesPolicy) {
        self.clock = clock
        self.policy = policy
    }

    var pullTimerRunning: Bool { pullTimer != nil }
    var subscribeRetryWaiting: Bool { subscribeTimer != nil }

    /// Starts what may run and stops what may not. Called on every change of the
    /// session's state.
    func update() {
        guard isActive() else {
            stopTimers()
            return
        }
        if pullTimer == nil { schedulePull() }
        if liveUpdatesOff, mayRetrySubscribe, subscribeTimer == nil { scheduleSubscribe() }
        if openStreams != nil, !streamsStable, stableTimer == nil { scheduleStable() }
    }

    /// A subscribe is about to start. Streams open before it are replaced.
    func subscribeStarting() {
        openStreams = nil
        endCounted = false
        streamsStable = false
        stableTimer?.cancel()
        stableTimer = nil
    }

    /// The streams of `streams` are open. The failure count stays until they have been
    /// open for `stableAfter` of active time.
    func subscribeSucceeded(streams: Int) {
        openStreams = streams
        endCounted = false
        streamsStable = false
        liveUpdatesOff = false
        mayRetrySubscribe = false
        subscribeTimer?.cancel()
        subscribeTimer = nil
        stableTimer?.cancel()
        stableTimer = nil
        update()
    }

    /// A subscribe failed. `retry` is false for a failure the next try would hit again.
    func subscribeFailed(retry: Bool) {
        openStreams = nil
        stableTimer?.cancel()
        stableTimer = nil
        liveUpdatesOff = true
        subscribeFailures += 1
        mayRetrySubscribe = retry
        subscribeTimer?.cancel()
        subscribeTimer = nil
        update()
    }

    /// Open streams stopped on their own. Streams that were stable start the waits again
    /// from the shortest; streams that ended sooner add one failure.
    ///
    /// `streams`: the generation the engine's report names. The engine tells the session
    /// through a hop to the main actor, so a report can arrive after a newer subscribe
    /// started or succeeded; one that is not about the open streams is dropped. Nil is the
    /// subscribe on its way finding its own streams gone on return.
    func liveEnded(streams: Int?) {
        if let streams {
            guard streams == openStreams else { return }
        }
        guard !endCounted else { return }
        endCounted = true
        openStreams = nil
        // Streams that ended before they were stable, even while still opening, add one.
        subscribeFailures = streamsStable ? 1 : subscribeFailures + 1
        streamsStable = false
        stableTimer?.cancel()
        stableTimer = nil
        liveUpdatesOff = true
        mayRetrySubscribe = true
        subscribeTimer?.cancel()
        subscribeTimer = nil
        update()
    }

    func stopTimers() {
        pullTimer?.cancel()
        pullTimer = nil
        stableTimer?.cancel()
        stableTimer = nil
        subscribeTimer?.cancel()
        subscribeTimer = nil
    }

    private func schedulePull() {
        pullTimer = clock.after(policy.pullInterval) { [weak self] in
            guard let self else { return }
            self.pullTimer = nil
            guard self.isActive() else { return }
            self.onTimedPull()
            self.update()
        }
    }

    private func scheduleStable() {
        stableTimer = clock.after(policy.stableAfter) { [weak self] in
            guard let self else { return }
            self.stableTimer = nil
            self.subscribeFailures = 0
            self.streamsStable = true
        }
    }

    private func scheduleSubscribe() {
        subscribeTimer = clock.after(policy.subscribeDelay(afterFailures: subscribeFailures)) { [weak self] in
            guard let self else { return }
            self.subscribeTimer = nil
            guard self.isActive(), self.liveUpdatesOff else { return }
            self.onRetrySubscribe()
        }
    }
}

// MARK: The session's side

extension NoteSyncSession {
    /// Whether the timers may run: unlocked with the sync running, in the foreground,
    /// online by the network watch, and the database not known to be behind.
    var liveFallbackMayRun: Bool {
        !syncStopped && !isClosed && !inBackground && wasOnline != false && databaseBehind == nil
    }

    func wireLiveUpdatesFallback() {
        fallback.isActive = { [weak self] in self?.liveFallbackMayRun ?? false }
        fallback.onTimedPull = { [weak self] in self?.timedPull() }
        fallback.onRetrySubscribe = { [weak self] in self?.retrySubscribe() }
        engine.observeRealtimeEnded { [weak self] generation in
            Task { @MainActor [weak self] in self?.realtimeEnded(streams: generation) }
        }
    }

    /// A tick of the timed pull: a full sync through the same entry point as every other
    /// trigger. Skipped while a sync or push runs, as the web skips it.
    func timedPull() {
        guard liveFallbackMayRun, running == nil else { return }
        timedPullRuns += 1
        requestFullSync()
    }

    /// The retry timer fired. Skipped while a subscribe is on its way: its answer sets
    /// the next retry, if one is needed.
    func retrySubscribe() {
        guard liveFallbackMayRun, !subscribing else { return }
        realtimeWanted = true
        subscribeRetries += 1
        fallback.retryTask = Task { [weak self] in await self?.startRealtimeIfWanted(catchUp: true) }
    }

    /// Open streams stopped on their own. Only the retry subscribes again (it sets
    /// `realtimeWanted`), so the timed pull does not add attempts outside its waits.
    /// `streams`: the generation the engine named, or nil from the subscribe's return.
    func realtimeEnded(streams: Int?) {
        guard !syncStopped, !isClosed else { return }
        fallback.liveEnded(streams: streams)
    }

    /// Subscribes when realtime is wanted, at the end of a full sync or from the retry
    /// timer. One subscribe at a time: a second asked for meanwhile is dropped, as the
    /// first one's answer covers it. Never while the database is behind: realtime stays
    /// wanted, and the full sync that finds the database caught up subscribes.
    ///
    /// `catchUp`: the retry timer's subscribe. Events sent while the streams were down
    /// are lost, so a subscribe that works asks for one full sync after it.
    func startRealtimeIfWanted(catchUp: Bool = false) async {
        guard !syncStopped, !inBackground, realtimeWanted, !subscribing,
              databaseBehind == nil, !schemaGate.blocksWrites else { return }
        realtimeWanted = false
        subscribing = true
        fallback.subscribeStarting()
        do {
            let streams = try await engine.startRealtime(source: parts.realtime, links: parts.server)
            subscribing = false
            if syncStopped {
                // Handled below.
            } else if engine.isRealtimeOpen(streams) {
                // A foreground or a network change that asked meanwhile is answered by
                // this subscribe: it started in the foreground, online.
                realtimeWanted = false
                fallback.subscribeSucceeded(streams: streams)
                if catchUp { requestCatchUpSync() }
            } else {
                // The streams ended while they were opening: the engine dropped them
                // and returned without an error. That is an end, not a success.
                realtimeEnded(streams: nil)
            }
        } catch LocalNoteDatabase.Failure.databaseBehind {
            // The database fell behind while this subscribe was on its way. Not a
            // failure of realtime: it stays wanted for the sync that clears the block.
            subscribing = false
            realtimeWanted = true
        } catch {
            subscribing = false
            // The retry timer tries again, and so do the next foreground and the network
            // coming back. Another full sync does not: the retry's waits set the pace.
            // The timed pull catches up meanwhile.
            if !syncStopped {
                if let failure = error as? SyncFailure, failure == .sessionEnded {
                    fallback.subscribeFailed(retry: false)
                    onSessionRefused?()
                } else {
                    // A refusal (another account, a store that may not write) would
                    // fail the same way every time: no timed retry for it.
                    fallback.subscribeFailed(retry: (error as? SyncFailure)?.isRetryable == true)
                }
            }
        }
        if syncStopped { engine.stopRealtime() }
    }

    /// One full sync after streams came back: it pulls what was sent while they were
    /// down. A sync already running may have pulled before the streams came back, so
    /// one more runs after it.
    private func requestCatchUpSync() {
        if running == nil {
            requestFullSync()
        } else {
            fullSyncAfterRunning()
        }
    }
}
