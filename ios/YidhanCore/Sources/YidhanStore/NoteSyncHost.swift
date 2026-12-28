import Foundation
import Observation
import YidhanCore

/// The sync engine's owner across sessions (milestone 168, session 5): what `AppSession`
/// talks to through `SessionSync`. `SessionFactory` builds it next to the session.
///
/// **The editing switch.** Everything here runs only for an account
/// `EditingPermission` allows. With the switch on, that is every signed-in account.
/// With it off, only the configured test account; for any other account `vaultOpened`
/// returns false before anything is built: no database file, no queue, no engine, no
/// socket, no request, and the library stays the read-only pull of 166-2.
/// `EditingSwitchTests` pins the switch's value.
///
/// **Sign-out.** The web clears its sync state, then deletes the offline database
/// (`AuthContext.signOut`: `clearSyncState`, then `clearOfflineData`), and both run.
/// Here the session's epoch bump stops and closes the sync (`vaultClosing`), then
/// `clearLocalData` deletes every local database. Queued work that never reached the
/// server is lost with it, as on the web, which does not warn either.
@MainActor
@Observable
public final class NoteSyncHost: SessionSync {
    public let testAccount: TestAccountSetting
    /// The open sync, for the unlocked test account. Nil otherwise.
    public private(set) var session: NoteSyncSession?

    @ObservationIgnored private let directory: URL?
    @ObservationIgnored private let makeParts: NoteSyncPartsBuilder
    @ObservationIgnored private let makeReachability: (@Sendable () -> any NetworkReachability)?
    @ObservationIgnored private let background: (any BackgroundTaskRunner)?
    @ObservationIgnored private let retryPolicy: RetryPolicy
    @ObservationIgnored private let clock: (any SyncClock)?
    @ObservationIgnored private let liveUpdates: LiveUpdatesPolicy
    /// The server's schema answer, shared by every store this host opens.
    @ObservationIgnored public let schemaGate = SchemaGate()
    /// Advisory minimum iOS client version gate, shared with `AppSession` and every sync session.
    @ObservationIgnored public let clientVersionGate: ClientVersionGate

    @ObservationIgnored public var onLocalChange: (@MainActor () -> Void)?
    @ObservationIgnored public var onSessionRefused: (@MainActor () -> Void)?

    /// Counts, for tests: stores opened, and local data deletions.
    @ObservationIgnored public private(set) var opens = 0
    @ObservationIgnored public private(set) var deletions = 0

    /// - Parameters:
    ///   - directory: where the per-user databases live. Nil: the app's default.
    ///   - makeParts: the server, realtime and schema reader for one user.
    ///   - makeReachability: the network watch. Nil: none (tests).
    ///   - background: `beginBackgroundTask`. Nil: none (tests, macOS).
    ///   - clock: the timed pull's and the subscribe retry's timers. Nil: `Task.sleep`.
    public init(
        testAccount: TestAccountSetting,
        directory: URL? = nil,
        clientVersionGate: ClientVersionGate = ClientVersionGate(),
        makeParts: @escaping NoteSyncPartsBuilder,
        makeReachability: (@Sendable () -> any NetworkReachability)? = nil,
        background: (any BackgroundTaskRunner)? = nil,
        retryPolicy: RetryPolicy = .standard,
        clock: (any SyncClock)? = nil,
        liveUpdates: LiveUpdatesPolicy = .standard
    ) {
        self.retryPolicy = retryPolicy
        self.clock = clock
        self.liveUpdates = liveUpdates
        self.testAccount = testAccount
        self.directory = directory
        self.clientVersionGate = clientVersionGate
        self.makeParts = makeParts
        self.makeReachability = makeReachability
        self.background = background
    }

    // MARK: SessionSync

    @discardableResult
    public func vaultOpened(userId: LowercaseUUID, keyHolder: VaultKeyHolder) -> Bool {
        // The editing switch. Checked first: no file, no part, nothing for any other
        // account.
        guard EditingPermission.allowsEditing(userId: userId, testAccount: testAccount) else { return false }
        guard keyHolder.userId == userId, keyHolder.keys != nil else { return false }
        if let session, session.userId == userId, !session.syncStopped { return true }
        vaultClosing()
        do {
            let store = try LocalNoteDatabase.open(userId: userId, testAccount: testAccount, directory: directory, schemaGate: schemaGate)
            opens += 1
            let parts: NoteSyncParts
            let session: NoteSyncSession
            do {
                parts = try makeParts(userId)
                session = try NoteSyncSession(
                    store: store, parts: parts, testAccount: testAccount, schemaGate: schemaGate,
                    clientVersionGate: clientVersionGate,
                    keyHolder: keyHolder, background: background, reachability: makeReachability?(),
                    retryPolicy: retryPolicy, clock: clock, liveUpdates: liveUpdates
                )
            } catch {
                try? store.close()
                throw error
            }
            session.onChange = { [weak self] in self?.onLocalChange?() }
            session.onSessionRefused = { [weak self] in self?.onSessionRefused?() }
            self.session = session
            session.start()
            return true
        } catch {
            return false
        }
    }

    public func vaultClosing() {
        guard let session else { return }
        self.session = nil
        session.close()
    }

    public func clearLocalData() {
        vaultClosing()
        deletions += 1
        // Kept drafts (issue 353) live in the same folders and go with them.
        try? LocalNoteDatabase.deleteAllLocalData(directory: directory ?? Self.defaultDirectoryIfPresent())
        KeptDrafts.forgetLosses(under: directory ?? Self.defaultDirectoryIfPresent())
    }

    public func appBecameActive() {
        session?.enterForeground()
    }

    public func appEnteredBackground() {
        session?.enterBackground()
    }

    public func isOpen(for userId: LowercaseUUID) -> Bool {
        guard let session else { return false }
        return session.userId == userId && !session.isClosed
    }

    public func localLibrary(keys: MasterKey, userId: LowercaseUUID, refresh: Bool) async -> Result<[LibraryNote], LibraryFailure> {
        guard let session, session.userId == userId, !session.isClosed else { return .failure(.server) }
        let store = session.store
        // The first open on this device: wait for the first sync, so the library does
        // not show an empty list while the notes are on their way.
        let waitForFirst = !session.firstSyncFinished && ((try? store.needsHydration()) ?? false)
        if refresh || waitForFirst {
            await session.syncAndWait()
        }
        guard !session.isClosed, self.session === session else { return .failure(.server) }
        // A pull that refused a plaintext row or another user's row: fail closed.
        if session.pullRefused { return .failure(.unsafeData) }
        // A pull to refresh that failed says so; the list already shown stays.
        if refresh, let failure = session.lastSyncFailure { return .failure(failure) }
        let result: Result<[LibraryNote], LibraryFailure> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try store.localLibrary(keys: keys, keysUserId: userId))
            } catch LocalNoteDatabase.LocalLibraryFailure.unsafeRow {
                return .failure(.unsafeData)
            } catch {
                return .failure(.server)
            }
        }.value
        if case .success(let notes) = result, notes.isEmpty, (try? store.needsHydration()) ?? false {
            // Nothing here yet and nothing reached: say why, as the read-only library does.
            return .failure(session.lastSyncFailure ?? (session.isOffline ? .offline : .server))
        }
        return result
    }

    /// Where the per-user folders are, without creating anything.
    var localDataDirectory: URL? { directory ?? Self.defaultDirectoryIfPresent() }

    /// The default directory, without creating anything on the way.
    private static func defaultDirectoryIfPresent() -> URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return support.appendingPathComponent("Yidhan", isDirectory: true).appendingPathComponent("LocalNotes", isDirectory: true)
    }
}
