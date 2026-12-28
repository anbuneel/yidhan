import Foundation
import Observation
import YidhanCore

/// The sync engine for one user and one unlock (milestone 168, session 5).
///
/// `NoteSyncHost` builds one after an unlock that holds keys, for the configured test
/// account only, and closes it on every way out of the unlocked vault. It owns the
/// engine (store, transport, drain, puller), realtime, the schema check, the triggers
/// and the background task.
///
/// Triggers (`useSyncEngine.ts` on the web): a full sync on unlock, on return to the
/// foreground and when the network comes back; a push after each local save. One sync
/// at a time. A full sync asked for while one runs joins it. A push asked for while a
/// sync runs waits for it, once, however many saves asked. A full sync asked for while
/// a push runs follows it, once.
///
/// Two stops:
/// - `stopSync()`, from the key holder's will-clear observer (lock, auto-lock, sign-out)
///   and from a background task that ran out of time: the engine stops, nothing new
///   starts. Saves still reach the store, so the editor's lock flush keeps its words.
/// - `close()`, right after the key is wiped: also closes the database. Nothing of this
///   session reads or writes after it.
@MainActor
@Observable
public final class NoteSyncSession {
    public let userId: LowercaseUUID
    @ObservationIgnored public let store: LocalNoteDatabase
    @ObservationIgnored public let engine: SyncEngine
    @ObservationIgnored let parts: NoteSyncParts
    @ObservationIgnored let schemaGate: SchemaGate
    @ObservationIgnored public let clientVersionGate: ClientVersionGate
    @ObservationIgnored private var clientVersionObserver: UUID?
    @ObservationIgnored private let background: (any BackgroundTaskRunner)?
    @ObservationIgnored private let reachability: (any NetworkReachability)?
    @ObservationIgnored private var keyObservation: KeyClearObservation?

    /// A sync or push is running.
    public private(set) var isSyncing = false
    /// The server database is behind this build. No write, local or remote, runs.
    public private(set) var databaseBehind: (applied: Int, required: Int)?
    /// This build is confirmed older than `schema_version.min_ios_version`.
    /// Local saves and pulls continue; outgoing sync sends pause until updated.
    public private(set) var clientOutdated: (client: Int, min: Int)?
    /// True while a manual "Check again" of `min_ios_version` is running.
    public private(set) var isCheckingClientVersion = false
    /// The last sync could not reach the server.
    public private(set) var isOffline = false
    /// What went wrong in the last full sync, for the library: `.offline` when a pull
    /// could not reach the server, `.server` for any other failure. Nil after a clean one.
    public private(set) var lastSyncFailure: LibraryFailure?
    /// A pull refused a plaintext row or another user's row (`PullRefusal`). A data
    /// incident: the library fails closed (`.unsafeData`) until a pull finishes clean.
    public private(set) var pullRefused = false
    /// Bumped each time the store changed under the library: a pull, a realtime event,
    /// a local save, a resolve.
    public private(set) var revision = 0
    /// Bumped whenever the queue may have changed: a sync or push finished, a local
    /// change, a resolve, a retry. The library's sync line reads the queue again on it.
    public private(set) var queueRevision = 0
    /// The network watch last said offline. Before its first answer: false.
    public private(set) var networkOffline = false
    /// A "Retry blocked changes" runs (`NoteSyncSession+BlockedChanges.swift`).
    public internal(set) var isRetryingBlocked = false
    /// No sync, push or realtime runs any more.
    public private(set) var syncStopped = false
    /// The database is closed.
    public private(set) var isClosed = false

    /// Counts, for tests and the debug self-check.
    public private(set) var fullSyncRuns = 0
    public private(set) var pushRuns = 0
    /// Pushes asked for by the retry timer.
    public private(set) var retryRuns = 0
    public private(set) var fullSyncsFinished = 0
    /// Whether the first full sync since the unlock has finished.
    public private(set) var firstSyncFinished = false
    /// Full syncs asked for by the timed pull, and subscribes tried again by the retry
    /// timer (`LiveUpdatesFallback.swift`).
    public internal(set) var timedPullRuns = 0
    public internal(set) var subscribeRetries = 0
    /// Live updates were wanted and are not running. No reader sees it: as on the web,
    /// the timed pull covers the gap. For tests and the debug screen.
    public var liveUpdatesOff: Bool { fallback.liveUpdatesOff }

    @ObservationIgnored var onChange: (@MainActor () -> Void)?
    @ObservationIgnored var onSessionRefused: (@MainActor () -> Void)?

    enum Kind { case full, push }
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private(set) var running: Kind?
    @ObservationIgnored private var fullAgain = false
    @ObservationIgnored private var pushAgain = false
    @ObservationIgnored var realtimeWanted = true
    /// A subscribe is on its way. Another waits for its answer instead.
    @ObservationIgnored var subscribing = false
    @ObservationIgnored private(set) var inBackground = false
    @ObservationIgnored private var backgroundToken: Int?
    @ObservationIgnored private(set) var wasOnline: Bool?
    @ObservationIgnored let fallback: LiveUpdatesFallback
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    /// `DrainResult.nextAttemptAt` of the last drain that ran to its end: the earliest
    /// time an entry it tried and failed, or held in its retry delay, may go again.
    /// Nil when no drain ran, or it stopped or the session ended.
    @ObservationIgnored private var drainNextAttempt: Int64?
    @ObservationIgnored private let retryPolicy: RetryPolicy

    /// Builds the engine over `parts`. Every part refuses an account the test-account
    /// switch does not name, and so does the store, before any request.
    init(
        store: LocalNoteDatabase,
        parts: NoteSyncParts,
        testAccount: TestAccountSetting,
        schemaGate: SchemaGate,
        clientVersionGate: ClientVersionGate = ClientVersionGate(),
        keyHolder: VaultKeyHolder,
        background: (any BackgroundTaskRunner)?,
        reachability: (any NetworkReachability)?,
        retryPolicy: RetryPolicy = .standard,
        clock: (any SyncClock)? = nil,
        liveUpdates: LiveUpdatesPolicy = .standard
    ) throws {
        let transport = try ServerSyncTransport(store: store, server: parts.server, testAccount: testAccount, clientVersionGate: clientVersionGate)
        let drain = SyncDrain(store: store, transport: transport, clientVersionGate: clientVersionGate, policy: retryPolicy)
        self.retryPolicy = retryPolicy
        let puller = try SyncPuller(store: store, server: parts.server, testAccount: testAccount)
        engine = try SyncEngine(puller: puller, drain: drain)
        userId = store.userId
        self.store = store
        self.parts = parts
        self.schemaGate = schemaGate
        self.clientVersionGate = clientVersionGate
        self.background = background
        self.reachability = reachability
        fallback = LiveUpdatesFallback(clock: clock ?? TaskSyncClock(), policy: liveUpdates)
        // A gate shared with an earlier session may already know the database is behind.
        if case .databaseBehind(let applied, let required) = schemaGate.compatibility {
            databaseBehind = (applied, required)
        }
        clientOutdated = clientVersionGate.outdatedVersions
        clientVersionObserver = clientVersionGate.observe { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isClosed else { return }
                self.clientOutdated = self.clientVersionGate.outdatedVersions
            }
        }
        // Runs before the key is wiped, and before any note screen's flush, which
        // registers later: the engine stops first. A drain started earlier is stopped
        // here too; `close()` stops it again in case no key was held.
        keyObservation = keyHolder.observeWillClear { [weak self] in self?.stopSync() }
        engine.observeRealtime { [weak self] _, outcome in
            guard case .applied(let applied) = outcome else { return }
            switch applied {
            case .unchanged, .stale, .skippedLocalWork, .notHeld, .links(added: 0, removed: 0): return
            default: break
            }
            Task { @MainActor [weak self] in self?.storeChanged() }
        }
        wireLiveUpdatesFallback()
    }

    // MARK: Lifecycle

    /// The first full sync, then realtime, and the network watch.
    func start() {
        guard !syncStopped else { return }
        reachability?.start { [weak self] online in
            Task { @MainActor [weak self] in self?.networkChanged(online: online) }
        }
        requestFullSync()
        fallback.update()
    }

    /// Stops the engine and every trigger. Nothing new starts; saves still reach the
    /// store until `close()`.
    public func stopSync() {
        guard !syncStopped else { return }
        syncStopped = true
        keyObservation?.cancel()
        keyObservation = nil
        engine.observeRealtime(nil)
        engine.observeRealtimeEnded(nil)
        fallback.stopTimers()
        engine.stop()
        reachability?.stop()
        syncTask?.cancel()
        retryTask?.cancel()
        retryTask = nil
        fullAgain = false
        pushAgain = false
        endBackgroundTask()
    }

    /// Stops, then closes the database.
    public func close() {
        stopSync()
        guard !isClosed else { return }
        isClosed = true
        if let id = clientVersionObserver {
            clientVersionGate.removeObserver(id)
            clientVersionObserver = nil
        }
        onChange = nil
        onSessionRefused = nil
        try? store.close()
    }

    // MARK: Triggers

    /// A full sync: pull, then push, hydrating when due. Joins one already running.
    public func requestFullSync() {
        guard !syncStopped else { return }
        switch running {
        case .full: return
        case .push:
            fullAgain = true
            return
        case nil:
            run(.full)
        }
    }

    /// A full sync after the one running now, once (`LiveUpdatesFallback.swift`).
    func fullSyncAfterRunning() {
        guard !syncStopped, running != nil else { return }
        fullAgain = true
    }

    /// A push, after a local save. Waits for a running sync, once.
    public func requestPush() {
        guard !syncStopped else { return }
        if running != nil {
            pushAgain = true
            return
        }
        run(.push)
    }

    /// Runs a full sync and waits for one to finish. Pull to refresh.
    public func syncAndWait() async {
        let before = fullSyncsFinished
        requestFullSync()
        while !syncStopped, fullSyncsFinished == before, let task = syncTask {
            await task.value
        }
    }

    /// Waits until no sync runs. For tests and the debug self-check.
    public func settle() async {
        while let task = syncTask { await task.value }
    }

    func enterForeground() {
        inBackground = false
        endBackgroundTask()
        guard !syncStopped else { return }
        realtimeWanted = true
        engine.drain.connectionReturned()
        requestFullSync()
        fallback.update()
    }

    /// The app went to the background. The open note was flushed first, by the app. A
    /// sync running now, or the push of queued work, runs inside a background task.
    func enterBackground() {
        inBackground = true
        // No retry from the background: the next foreground runs a full sync anyway.
        retryTask?.cancel()
        retryTask = nil
        fallback.update()
        guard !syncStopped else { return }
        if running == nil, (try? store.queueCounts().pending ?? 0) ?? 0 > 0 {
            requestPush()
        }
        if running != nil { beginBackgroundTask() }
    }

    private func networkChanged(online: Bool) {
        let previous = wasOnline
        wasOnline = online
        networkOffline = !online
        if !online { isOffline = true }
        fallback.update()
        guard !syncStopped, online, previous == false else { return }
        realtimeWanted = true
        engine.drain.connectionReturned()
        // In the background nothing new starts: the return to the foreground syncs.
        guard !inBackground else { return }
        requestFullSync()
    }

    // MARK: Running

    private func run(_ kind: Kind) {
        // As the web, which sends nothing while `navigator.onLine` is false: no attempt
        // while the network watch says offline, so a queued write gains no retry and no
        // back-off delay. The watch coming back runs a full sync.
        guard wasOnline != false else {
            // Nothing runs, so a background task begun for it must end here (a
            // follow-up latched by `finished` lands here too).
            if running == nil { endBackgroundTask() }
            return
        }
        retryTask?.cancel()
        retryTask = nil
        drainNextAttempt = nil
        running = kind
        isSyncing = true
        if inBackground { beginBackgroundTask() }
        syncTask = Task { [weak self] in
            guard let self else { return }
            switch kind {
            case .full: await self.performFullSync()
            case .push: await self.performPush()
            }
            self.finished(kind)
        }
    }

    private func finished(_ kind: Kind) {
        syncTask = nil
        running = nil
        isSyncing = false
        queueChanged()
        if kind == .full {
            fullSyncsFinished += 1
            firstSyncFinished = true
        }
        guard !syncStopped else { return }
        if fullAgain {
            fullAgain = false
            pushAgain = false
            run(.full)
        } else if pushAgain {
            pushAgain = false
            run(.push)
        } else {
            endBackgroundTask()
            scheduleRetry()
        }
        fallback.update()
    }

    /// The shortest wait before a retry push, when the time an entry may go again has
    /// already passed.
    static let retryFloorMilliseconds: Int64 = 250

    /// The web retries on a 60-second timer. iOS instead asks for one push when the
    /// first entry that failed may be sent again, in the foreground only. Each failure
    /// lengthens the wait (`RetryPolicy`), and a blocked entry is never retried.
    ///
    /// Two sources, told apart by who left the entry:
    /// - The drain that just ran. Every entry it tried and failed, or held only for its
    ///   retry delay, is in `DrainResult.nextAttemptAt`. That entry always gets a timer.
    ///   Its time may already be past: a later batch was slow, or another entry was
    ///   sent meanwhile. Past means soon, after `retryFloorMilliseconds`. This cannot
    ///   loop: the next push sends that entry, and a new failure sets a new delay, up to
    ///   the five tries before a block. A drain that stopped (a refusal, a lock) or whose
    ///   session ended gives no time: the next push would be refused the same way.
    /// - The queue. Any other entry gets a timer only for a time still ahead. An entry
    ///   already due that no drain tried was left alone for another reason, and asking
    ///   again at once would loop.
    private func scheduleRetry() {
        retryTask?.cancel()
        retryTask = nil
        guard !syncStopped, !inBackground, wasOnline != false, let entries = try? store.drainableQueue().ready else { return }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        var due = entries.compactMap { retryPolicy.earliestNextAttempt(for: $0, now: now) }.filter { $0 > now }.min()
        if let next = drainNextAttempt, !entries.isEmpty {
            let soon = max(next, now + Self.retryFloorMilliseconds)
            due = min(due ?? soon, soon)
        }
        drainNextAttempt = nil
        guard let due else { return }
        let wait = max(due - now, 0) + 20
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(wait))
            guard !Task.isCancelled, self?.inBackground == false else { return }
            self?.retryRuns += 1
            self?.requestPush()
        }
    }

    private func performFullSync() async {
        fullSyncRuns += 1
        guard await schemaAllowsWrites() else { return }
        // Recheck min_ios_version on every full sync (unlock, foreground, reconnect,
        // pull-to-refresh). Never cache `.ok` forever; pulls still run when outdated.
        _ = await refreshClientVersion()
        guard !syncStopped else { return }
        do {
            let outcome = try await engine.syncHydratingWhenDue()
            guard !syncStopped else { return }
            if outcome.sync?.push?.sessionEnded == true {
                handle(SyncFailure.sessionEnded)
                return
            }
            if let push = outcome.sync?.push { drainNextAttempt = Self.nextAttempt(of: push) }
            pullRefused = false
            lastSyncFailure = Self.failure(of: outcome)
            isOffline = lastSyncFailure == .offline
            if Self.changedStore(outcome) { storeChanged() }
        } catch {
            guard !syncStopped else { return }
            handle(error)
            if error is PullRefusal {
                pullRefused = true
                lastSyncFailure = .unsafeData
                storeChanged()
            } else if let failure = error as? SyncFailure, failure != .sessionEnded {
                lastSyncFailure = failure.isRetryable && failure.urlError != nil ? .offline : .server
            } else if !(error is SyncFailure) {
                lastSyncFailure = .server
            }
        }
        await startRealtimeIfWanted()
    }

    private func performPush() async {
        pushRuns += 1
        guard await schemaAllowsWrites() else { return }
        guard await clientVersionAllowsSends() else { return }
        do {
            let result = try await engine.processQueue()
            guard !syncStopped else { return }
            if result.sessionEnded {
                handle(SyncFailure.sessionEnded)
                return
            }
            drainNextAttempt = Self.nextAttempt(of: result)
            if result.processed > 0 || result.conflicts > 0 { storeChanged() }
        } catch {
            guard !syncStopped else { return }
            handle(error)
        }
    }

    /// When a drain's failed or delay-held entries may go again, or nil when the drain
    /// stopped early: its entries were left alone for a reason a retry would hit again.
    private static func nextAttempt(of result: DrainResult) -> Int64? {
        guard !result.stopped, !result.sessionEnded else { return nil }
        return result.nextAttemptAt
    }

    /// Reads `schema_version` until it has a definite answer. A database known to be
    /// behind stops every write, and the app says so.
    private func schemaAllowsWrites() async -> Bool {
        if case .ok = schemaGate.compatibility { return true }
        let read = await parts.readSchema()
        guard !syncStopped else { return false }
        let answer = SchemaGuard.classify(read)
        if case .databaseBehind(let applied, let required) = answer {
            schemaGate.update(answer)
            databaseBehind = (applied, required)
            return false
        }
        // Only a definite "ok" clears a database known to be behind. A re-read that is
        // offline or fails proves nothing: the block stays, and so does the notice.
        if case .databaseBehind = schemaGate.compatibility, !Self.isOK(answer) { return false }
        schemaGate.update(answer)
        databaseBehind = nil
        return true
    }

    private static func isOK(_ compatibility: SchemaCompatibility) -> Bool {
        if case .ok = compatibility { return true }
        return false
    }

    /// Reads `schema_version.min_ios_version` in a separate fail-open request and updates
    /// `clientVersionGate`. Never caches `.ok` forever; retains a confirmed outdated floor
    /// across offline drops.
    @discardableResult
    public func refreshClientVersion() async -> ClientVersionStatus {
        guard !syncStopped else { return clientVersionGate.status }
        let read: ClientVersionRead
        if wasOnline == false {
            read = .offline
        } else {
            read = await parts.readClientVersion()
        }
        guard !syncStopped else { return clientVersionGate.status }
        let status = clientVersionGate.apply(read)
        clientOutdated = clientVersionGate.outdatedVersions
        return status
    }

    /// Rechecks `min_ios_version` before sending and returns true when sending is allowed.
    func clientVersionAllowsSends() async -> Bool {
        let status = await refreshClientVersion()
        guard !syncStopped else { return false }
        return !ClientVersionGuard.blocksSends(status) && !clientVersionGate.blocksSends
    }

    /// Manual "Check again" from the update banner. If the server lowered `min_ios_version`,
    /// resumes syncing queued changes.
    public func checkClientVersionAndResume() async {
        guard !syncStopped, !isCheckingClientVersion else { return }
        isCheckingClientVersion = true
        defer { isCheckingClientVersion = false }
        let status = await refreshClientVersion()
        guard !syncStopped, !ClientVersionGuard.blocksSends(status), !clientVersionGate.blocksSends else { return }
        requestFullSync()
    }

    private func handle(_ error: any Error) {
        if let failure = error as? SyncFailure {
            if failure == .sessionEnded {
                onSessionRefused?()
                return
            }
            if failure.isRetryable { isOffline = true }
        }
    }

    /// The library's word for a sync's recorded pull errors. Thrown failures are
    /// handled where they are caught.
    private static func failure(of outcome: SyncEngine.DueSyncOutcome) -> LibraryFailure? {
        var errors: [PullError] = outcome.sync?.pull?.errors ?? []
        if let hydration = outcome.hydration {
            switch hydration {
            case .complete(let pull), .incomplete(let pull): errors += pull.errors
            default: break
            }
        }
        guard !errors.isEmpty else { return nil }
        return errors.contains { $0.failure.urlError != nil && $0.failure.isRetryable } ? .offline : .server
    }

    private static func changedStore(_ outcome: SyncEngine.DueSyncOutcome) -> Bool {
        if let hydration = outcome.hydration, case .complete(let pull) = hydration, changed(pull) { return true }
        if let hydration = outcome.hydration, case .incomplete(let pull) = hydration, changed(pull) { return true }
        guard let sync = outcome.sync else { return false }
        if let pull = sync.pull, changed(pull) { return true }
        if let push = sync.push, push.processed > 0 || push.conflicts > 0 { return true }
        return false
    }

    private static func changed(_ pull: PullResult) -> Bool {
        pull.pulledNotes > 0 || pull.pulledTags > 0 || pull.deletedNotes > 0 || pull.deletedTags > 0
            || pull.linksAdded > 0 || pull.linksRemoved > 0
    }

    func storeChanged() {
        guard !isClosed else { return }
        revision += 1
        queueChanged()
        onChange?()
    }

    func queueChanged() {
        guard !isClosed else { return }
        queueRevision += 1
    }

    // MARK: Background task

    private func beginBackgroundTask() {
        guard backgroundToken == nil, let background else { return }
        backgroundToken = background.begin { [weak self] in self?.backgroundTimeRanOut() }
    }

    /// The system's time ran out mid-sync. The engine stops cleanly: a batch already
    /// sent records what came back, and every entry not sent stays queued, as it was.
    /// The next foreground starts a fresh sync.
    private func backgroundTimeRanOut() {
        engine.stop()
        syncTask?.cancel()
        fullAgain = false
        pushAgain = false
        realtimeWanted = true
        endBackgroundTask()
    }

    private func endBackgroundTask() {
        guard let token = backgroundToken else { return }
        backgroundToken = nil
        background?.end(token)
    }

    // MARK: Notes

    /// Whether a note may be edited now: the test account (the store checks again) and
    /// a database that is not known to be behind.
    public var mayEdit: Bool { !isClosed && !schemaGate.blocksWrites }

    /// Opens a stored note for the note screen, with the store its autosaver writes to.
    /// Nil when the note is gone. A row that will not open is `.locked`: never edited,
    /// never saved over. A plaintext row (which this table cannot hold) opens locked too.
    public func openNote(_ noteId: LowercaseUUID, keys: MasterKey) -> (opening: NoteScreenOpening, store: EditorNoteStore)? {
        guard !isClosed, let row = try? store.note(id: noteId) else { return nil }
        let opening = (try? NoteScreenOpening.open(row.fields, noteId: noteId, userId: userId, keys: keys, mayEdit: mayEdit)) ?? .locked
        return (opening, EditorNoteStore(session: self, basedOn: row.contentHash))
    }

    /// A new, empty note. Nil when editing is off.
    public func newNote() -> (opening: NoteScreenOpening, store: EditorNoteStore)? {
        guard mayEdit else { return nil }
        return (.editable(.newNote(userId: userId)), EditorNoteStore(session: self, basedOn: nil))
    }

    /// The stored row of a note, for the note screen's status line and for another
    /// device's newer copy.
    public func storedNote(_ noteId: LowercaseUUID) -> StoredNoteRow? {
        guard !isClosed else { return nil }
        return try? store.note(id: noteId)
    }

    /// Another device's newer copy of the open note, for the note screen to show: the
    /// stored row is synced, not trashed, opens, and is not the version the editor's
    /// words are based on. Nil otherwise, and always for a new note (nothing to compare).
    /// The caller shows it only when the screen holds no unsaved words; with unsaved
    /// words the next save records a conflict instead (`applyEditorSave`).
    public func newerCopy(of noteId: LowercaseUUID, basedOn: String?, keys: MasterKey) -> (note: NoteForEditing, contentHash: String)? {
        guard let basedOn, let row = storedNote(noteId), row.syncStatus == "synced", row.deletedAt == nil, row.contentHash != basedOn else { return nil }
        guard case .editable(let note)? = try? NoteScreenOpening.open(row.fields, noteId: noteId, userId: userId, keys: keys, mayEdit: mayEdit) else { return nil }
        return (note, row.contentHash)
    }

    /// Whether the server confirmed this content of the note: the status line's "Synced".
    public func isConfirmed(_ noteId: LowercaseUUID, contentHash: String?) -> Bool {
        guard !isClosed, let contentHash else { return false }
        return (try? store.isServerConfirmed(noteId: noteId, contentHash: contentHash)) ?? false
    }

    fileprivate func didSave(_ outcome: EditorSaveOutcome) {
        storeChanged()
        requestPush()
    }

    /// Runs one local change from the library, the note screen or the faded view (172-1):
    /// a pin, a tag change, a trash, a restore or a delete. When it changed something:
    /// one library reload and one push request, as after a save. Nothing waits for the
    /// network. Refused once the sync stopped (lock, auto-lock, sign-out): nothing is
    /// written then, and nothing is sent.
    @discardableResult
    public func applyLocalChange<Result>(_ change: (LocalNoteDatabase) throws -> Result, changed: (Result) -> Bool) throws -> Result {
        guard !isClosed, !syncStopped else { throw LocalChangeStopped() }
        let result = try change(store)
        if changed(result) {
            storeChanged()
            requestPush()
        }
        return result
    }

    // MARK: Conflicts

    public func conflictPreview(noteId: LowercaseUUID, keys: MasterKey) throws -> NoteConflictPreview? {
        try store.conflictPreview(noteId: noteId, keys: keys, keysUserId: userId)
    }

    public func resolveConflict(noteId: LowercaseUUID, choice: NoteConflictChoice, expected: NoteConflictToken, keys: MasterKey) async throws {
        guard !syncStopped else { throw ConflictResolveError.stopped }
        _ = try await engine.resolveConflict(noteId: noteId, choice: choice, expected: expected, keys: keys, keysUserId: userId)
        storeChanged()
        requestPush()
    }
}

/// The store the open note's autosaver writes to (168-5). It saves through
/// `applyEditorSave`, so a version another device sent while the editor held older
/// words is kept as a conflict, never written over. After each save it asks for a push.
public final class EditorNoteStore: NoteWriteStore {
    public let userId: LowercaseUUID
    private weak var session: NoteSyncSession?
    private let store: LocalNoteDatabase
    /// The content hash the editor's words are based on. Nil for a new note.
    public private(set) var basedOn: String?
    /// Runs after each save that reached the store (issue 353: a kept draft whose words
    /// this screen holds is deleted then).
    public var onSaved: (@MainActor () -> Void)?

    @MainActor
    init(session: NoteSyncSession, basedOn: String?) {
        self.session = session
        store = session.store
        userId = session.userId
        self.basedOn = basedOn
    }

    public func apply(_ write: NoteWrite) throws {
        let outcome = try store.applyEditorSave(write, basedOn: basedOn)
        basedOn = write.encrypted.contentHash
        let session = self.session, onSaved = self.onSaved
        MainActor.assumeIsolated {
            session?.didSave(outcome)
            onSaved?()
        }
    }

    /// The editor now shows another device's copy, whose hash this is.
    public func adopt(contentHash: String) {
        basedOn = contentHash
    }
}

/// A local change asked for after the sync stopped: the vault is locking or locked.
public struct LocalChangeStopped: Error, Equatable, Sendable {}
