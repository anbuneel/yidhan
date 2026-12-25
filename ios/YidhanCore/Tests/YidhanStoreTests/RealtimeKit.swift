import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// Shared by the realtime, conflict and hydration tests (168-4). Every id, name and
// ciphertext here is fake; the encrypted versions are made-up words under a test key.

/// A realtime source that never opens a socket. `send` delivers an event as an open
/// stream would. `sendLate` delivers it through the handler even after a cancel, as a
/// socket message already in flight would.
final class FakeRealtimeSource: RealtimeSource, @unchecked Sendable {
    let userId: LowercaseUUID
    private let lock = NSLock()
    private var handler: (@Sendable (RealtimeEvent) -> Void)?
    private var lastHandler: (@Sendable (RealtimeEvent) -> Void)?
    private(set) var subscribeCount = 0
    private(set) var cancelCount = 0
    /// Every subscribe asked for, failed ones too.
    private(set) var attempts = 0
    private var onEnded: (@Sendable () -> Void)?
    /// Every subscribe's `onEnded`, kept after a cancel, as a late status change would.
    private var allEndings: [@Sendable () -> Void] = []
    var failSubscribe = false
    /// Thrown by every subscribe while set, in place of the transport failure.
    var subscribeError: (any Error)?
    /// How long a subscribe takes before it answers, as joining channels does.
    var subscribeDelay: Duration?
    /// Holds the next subscribe until the test opens it.
    var subscribeHold: SubscribeHold?
    /// Runs inside a subscribe that works, after the streams are open and before the
    /// handle is returned: a channel that ends while the subscribe is still returning.
    var beforeReturning: (@Sendable () -> Void)?
    /// How long a cancel takes, as removing a channel over the socket does. The fake's
    /// channels are shared by name, as the real source's are: a late cancel of an old
    /// handle closes the stream a newer subscribe opened.
    var cancelDelay: Duration?

    init(userId: LowercaseUUID = StoreTestKit.testUser) {
        self.userId = userId
    }

    func subscribe(_ handler: @escaping @Sendable (RealtimeEvent) -> Void) async throws -> any RealtimeHandle {
        try await subscribe(handler, onEnded: {})
    }

    func subscribe(_ handler: @escaping @Sendable (RealtimeEvent) -> Void, onEnded: @escaping @Sendable () -> Void) async throws -> any RealtimeHandle {
        let (delay, hold): (Duration?, SubscribeHold?) = lock.withLock {
            attempts += 1
            defer { subscribeHold = nil }
            return (subscribeDelay, subscribeHold)
        }
        if let delay { try? await Task.sleep(for: delay) }
        await hold?.wait()
        try lock.withLock {
            if let subscribeError { throw subscribeError }
            if failSubscribe { throw SyncFailure.transport(URLError(.cannotConnectToHost)) }
            subscribeCount += 1
            self.handler = handler
            lastHandler = handler
            self.onEnded = onEnded
            allEndings.append(onEnded)
        }
        let before = lock.withLock { beforeReturning }
        before?()
        return Handle(source: self)
    }

    /// The `onEnded` of the `index`th subscribe that worked, called late: after its
    /// streams were cancelled or replaced.
    func endLate(_ index: Int) {
        let ending = lock.withLock { allEndings[index] }
        ending()
    }

    /// The server closes the open streams: no more events, and the subscriber is told.
    func end() {
        let onEnded: (@Sendable () -> Void)? = lock.withLock {
            defer {
                handler = nil
                self.onEnded = nil
            }
            return handler == nil ? nil : self.onEnded
        }
        onEnded?()
    }

    var isOpen: Bool { lock.withLock { handler != nil } }

    @discardableResult
    func send(_ event: RealtimeEvent) -> Bool {
        let handler = lock.withLock { self.handler }
        handler?(event)
        return handler != nil
    }

    func sendLate(_ event: RealtimeEvent) {
        let handler = lock.withLock { lastHandler }
        handler?(event)
    }

    fileprivate func cancel() {
        lock.withLock {
            handler = nil
            onEnded = nil
            cancelCount += 1
        }
    }

    private struct Handle: RealtimeHandle {
        let source: FakeRealtimeSource
        func cancel() async {
            if let delay = source.cancelDelay { try? await Task.sleep(for: delay) }
            source.cancel()
        }
    }
}

/// Collects realtime outcomes.
final class OutcomeLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(RealtimeEvent, RealtimeOutcome)] = []
    func add(_ event: RealtimeEvent, _ outcome: RealtimeOutcome) { lock.withLock { items.append((event, outcome)) } }
    var outcomes: [RealtimeOutcome] { lock.withLock { items.map(\.1) } }
}

extension WriteHarness {
    /// The fake server's row for `id`, as a realtime INSERT or UPDATE carries it.
    func serverRow(_ id: String) throws -> ServerNoteRow {
        let row = try #require(fake.note(id))
        let data = try JSONSerialization.data(withJSONObject: row.json)
        return try JSONDecoder().decode(ServerNoteRow.self, from: data)
    }

    func upsertEvent(_ id: String) throws -> RealtimeEvent { .noteUpserted(try serverRow(id)) }

    func tagEvent(_ id: String) throws -> RealtimeEvent {
        let row = try #require(fake.tags.first { $0.id == id })
        return .tagUpserted(ServerTagVersion(id: row.id, name: row.name, color: row.color, createdAt: row.createdAt, updatedAt: row.updatedAt), userId: row.userId)
    }

    /// An engine with realtime started on a fake source.
    func realtimeEngine(source: FakeRealtimeSource = FakeRealtimeSource(), puller: SyncPuller? = nil) async throws -> (SyncEngine, FakeRealtimeSource, OutcomeLog) {
        let engine = try SyncEngine(puller: try puller ?? self.puller(), drain: try drain())
        let log = OutcomeLog()
        engine.observeRealtime { log.add($0, $1) }
        try await engine.startRealtime(source: source, links: try server())
        return (engine, source, log)
    }

    /// The words of a note under `key`, encrypted for the server as another device
    /// would write them: a real ciphertext the conflict screen can open.
    func encrypted(_ noteId: String, title: String, html: String, key: MasterKey = StoreTestKit.key()) throws -> EncryptedNote {
        try NoteCipher.encrypt(ValidatedNote(title: title, content: html), noteId: LowercaseUUID(noteId)!, userId: Kit.testUser, keys: key)
    }

    /// Another device saves new words for `id` on the server.
    func otherDeviceWrites(_ id: String, title: String = "Fake other title", html: String = "<p>Fake other words</p>", key: MasterKey = StoreTestKit.key(), updatedAt: String? = nil) throws {
        let sealed = try encrypted(id, title: title, html: html, key: key)
        var row = try #require(fake.note(id))
        row.encryptedPayload = sealed.ciphertext
        row.encryptionIv = sealed.iv
        row.contentHash = sealed.contentHash
        row.updatedAt = updatedAt ?? fake.nextStamp()
        row.displayUpdatedAt = row.updatedAt
        fake.put(row)
    }

    /// A note in conflict: made here and pushed, then edited on another device and here,
    /// then pushed again, which records the conflict. Returns its id.
    func contentConflict(
        mine: (String, String) = ("Fake local title", "<p>Fake local words</p>"),
        other: (String, String) = ("Fake other title", "<p>Fake other words</p>"),
        otherKey: MasterKey = StoreTestKit.key(),
        otherFades: Bool = false
    ) async throws -> String {
        let id = try createNote(title: "Fake first title", html: "<p>Fake first words</p>")
        try await runDrain()
        try otherDeviceWrites(id, title: other.0, html: other.1, key: otherKey)
        if otherFades {
            var row = try #require(fake.note(id))
            row.updatedAt = fake.nextStamp()
            row.deletedAt = row.updatedAt
            fake.put(row)
        }
        try edit(id, title: mine.0, html: mine.1)
        try await runDrain()
        let row = try local(id)
        #expect(row.syncStatus == "conflict")
        #expect(try store.noteConflict(noteId: id) != nil)
        return id
    }

    /// A pending note, deleted on another device, with the delete applied by realtime:
    /// a delete conflict. Returns its id.
    func deleteConflict(withTag tagId: String? = nil) async throws -> String {
        let id = try createNote(title: "Fake first title", html: "<p>Fake first words</p>")
        try await runDrain()
        if let tagId {
            serverTag(id: tagId)
            try seedSyncedTag(tagId)
            serverLink(id, tagId)
            try seedLink(id, tagId)
        }
        try edit(id, title: "Fake local title", html: "<p>Fake local words</p>")
        fake.otherDeviceDeletes(id)
        #expect(try store.applyRealtimeNoteDelete(id: id, at: clock) == .conflictRecorded)
        return id
    }

    /// The token of the conflict stored now for `id`, as a fresh preview would carry it.
    /// A made-up one when there is none, so a resolve reaches its own `noConflict`.
    func token(_ id: String) throws -> NoteConflictToken {
        try store.currentConflictToken(id) ?? NoteConflictToken(serverDeleted: false, serverUpdatedAtRaw: nil, serverContentHash: nil, localContentHash: "", localUpdatedAt: 0, localSyncStatus: "")
    }

    func decrypted(_ id: String, key: MasterKey = StoreTestKit.key()) throws -> (title: String, content: String) {
        try StoreTestKit.decrypt(try local(id), key: key)
    }

    /// Every local note other than `ids`.
    func otherNotes(than ids: Set<String>) throws -> [StoredNoteRow] {
        try store.queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM notes ORDER BY id").map(StoredNoteRow.init(row:))
        }.filter { !ids.contains($0.id) }
    }

    func cursorRow(_ entity: String) throws -> Int64? {
        try store.queue.read { db in try Int64.fetchOne(db, sql: "SELECT cursor FROM pullCursors WHERE entity = ?", arguments: [entity]) }
    }
}

/// A subscribe held until the test opens it.
final class SubscribeHold: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var arrived = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var arrivals: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        let arriving: [CheckedContinuation<Void, Never>] = lock.withLock {
            arrived = true
            defer { arrivals = [] }
            return arrivals
        }
        arriving.forEach { $0.resume() }
        await withCheckedContinuation { continuation in
            let now = lock.withLock {
                if isOpen { return true }
                waiters.append(continuation)
                return false
            }
            if now { continuation.resume() }
        }
    }

    func untilArrived() async {
        await withCheckedContinuation { continuation in
            let now = lock.withLock {
                if arrived { return true }
                arrivals.append(continuation)
                return false
            }
            if now { continuation.resume() }
        }
    }

    func open() {
        let waiting: [CheckedContinuation<Void, Never>] = lock.withLock {
            isOpen = true
            defer { waiters = [] }
            return waiters
        }
        waiting.forEach { $0.resume() }
    }
}
