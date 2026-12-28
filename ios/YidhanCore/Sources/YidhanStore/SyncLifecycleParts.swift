import Foundation
import Network
import YidhanCore

/// What the sync owner needs from the network side for one user (168-5). `SessionFactory`
/// builds it over Supabase; tests and the debug self-check build it over fakes, so no
/// test and no simulator run reaches a real server.
public struct NoteSyncParts: Sendable {
    /// One value serves the writes, the pulls and realtime's per-note link reads, as
    /// `SupabaseNoteWriteServer` does.
    public let server: any NoteWriteServer & NotePullServer & NoteLinkReader
    public let realtime: any RealtimeSource
    /// Reads `schema_version` (`checkSchemaCompatibility` on the web).
    public let readSchema: @Sendable () async -> SchemaVersionRead
    /// Reads `schema_version.min_ios_version` in a separate fail-open request (P2 PR 3).
    public let readClientVersion: @Sendable () async -> ClientVersionRead
    /// The `note_shares` gateway (172-3). Nil: no letters in this session.
    public let letters: (any LetterServer)?

    public init(
        server: any NoteWriteServer & NotePullServer & NoteLinkReader,
        realtime: any RealtimeSource,
        readSchema: @escaping @Sendable () async -> SchemaVersionRead,
        readClientVersion: @escaping @Sendable () async -> ClientVersionRead = { .threw },
        letters: (any LetterServer)? = nil
    ) {
        self.server = server
        self.realtime = realtime
        self.readSchema = readSchema
        self.readClientVersion = readClientVersion
        self.letters = letters
    }
}

/// Builds the parts for one user. Throws for an account the test-account switch does
/// not name; every part checks again.
public typealias NoteSyncPartsBuilder = @Sendable (LowercaseUUID) throws -> NoteSyncParts

/// A task iOS lets run on after the app goes to the background
/// (`UIApplication.beginBackgroundTask`). The app supplies the UIKit one; tests use a
/// fake that expires on request.
@MainActor
public protocol BackgroundTaskRunner: AnyObject {
    /// Nil when the system gives no time.
    func begin(expiration: @escaping @MainActor () -> Void) -> Int?
    func end(_ token: Int)
}

/// Says when the network comes back (`NWPathMonitor` in the app).
public protocol NetworkReachability: AnyObject, Sendable {
    /// Calls `onChange` with true when a usable path appears, false when it goes.
    func start(_ onChange: @escaping @Sendable (Bool) -> Void)
    func stop()
}

/// `NWPathMonitor`. Reports each change of `satisfied`, on its own queue.
public final class PathReachability: NetworkReachability, @unchecked Sendable {
    private let lock = NSLock()
    private var monitor: NWPathMonitor?

    public init() {}

    public func start(_ onChange: @escaping @Sendable (Bool) -> Void) {
        let monitor = NWPathMonitor()
        lock.withLock {
            self.monitor?.cancel()
            self.monitor = monitor
        }
        monitor.pathUpdateHandler = { path in onChange(path.status == .satisfied) }
        monitor.start(queue: DispatchQueue(label: "com.yidhan.app.reachability"))
    }

    public func stop() {
        let monitor = lock.withLock {
            defer { self.monitor = nil }
            return self.monitor
        }
        monitor?.cancel()
    }
}
