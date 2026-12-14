import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore

// Shared by the queue and drain tests. Every id and note text here is made up.

/// A transport that never reaches a server. It records every send and answers from
/// `respond`, which gets the entry and how many times that entry has been sent.
final class FakeTransport: SyncTransport, @unchecked Sendable {
    let userId: LowercaseUUID
    private let lock = NSLock()
    private var _sent: [QueueEntryRow] = []
    private var _events: [String] = []
    private var attempts: [String: Int] = [:]
    private var inFlight = 0
    private var _maxInFlight = 0
    var respond: @Sendable (QueueEntryRow, Int) async -> SyncSendOutcome
    /// When set, each send waits (up to two seconds) until this many sends have
    /// started, so a test sees sends overlap without depending on timing.
    var holdUntilStarted: Int?

    init(userId: LowercaseUUID = StoreTestKit.testUser, respond: @escaping @Sendable (QueueEntryRow, Int) async -> SyncSendOutcome = { _, _ in .processed }) {
        self.userId = userId
        self.respond = respond
    }

    var sent: [QueueEntryRow] { lock.withLock { _sent } }
    var sentMutationIds: [String] { sent.map(\.clientMutationId) }
    var events: [String] { lock.withLock { _events } }
    var maxInFlight: Int { lock.withLock { _maxInFlight } }

    func send(_ entry: QueueEntryRow) async -> SyncSendOutcome {
        let attempt: Int = lock.withLock {
            _sent.append(entry)
            _events.append("start \(entry.entityKey)")
            attempts[entry.clientMutationId, default: 0] += 1
            inFlight += 1
            _maxInFlight = max(_maxInFlight, inFlight)
            return attempts[entry.clientMutationId]!
        }
        if let target = holdUntilStarted {
            let deadline = ContinuousClock.now + .seconds(2)
            while lock.withLock({ _sent.count }) < target, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(2))
            }
        }
        let outcome = await respond(entry, attempt)
        lock.withLock {
            inFlight -= 1
            _events.append("end \(entry.entityKey)")
        }
        return outcome
    }
}

enum SyncKit {
    static let now = StoreTestKit.now
    static let hour: TimeInterval = 60 * 60

    static func id() -> String { UUID().uuidString.lowercased() }

    static func drain(_ store: LocalNoteDatabase, _ transport: FakeTransport, policy: RetryPolicy = .immediate, at date: Date = now) -> SyncDrain {
        SyncDrain(store: store, transport: transport, policy: policy, now: { date })
    }

    /// A new note's row and queued create, through `apply`, as the editor writes it.
    @discardableResult
    static func createNote(in store: LocalNoteDatabase, title: String = "Fake title", html: String = "<p>Fake body</p>", key: MasterKey = StoreTestKit.key(), at date: Date = now) throws -> String {
        let note = NoteForEditing.newNote(userId: store.userId)
        try store.apply(StoreTestKit.write(title, html, for: note, key: key, at: date))
        return note.noteId.value
    }

    @discardableResult
    static func tagCreate(_ store: LocalNoteDatabase, tagId: String = id(), at date: Date = now) throws -> String {
        try store.enqueue(.create, entityType: .tag, entityId: tagId, payload: #"{"name":"Fake","color":"gold"}"#, at: date)
        return tagId
    }

    @discardableResult
    static func addTag(_ store: LocalNoteDatabase, noteId: String, tagId: String, at date: Date = now) throws -> String {
        try store.enqueue(.addTag, entityType: .noteTag, entityId: "\(noteId):\(tagId)", payload: #"{"noteId":"\#(noteId)","tagId":"\#(tagId)"}"#, at: date)
    }

    @discardableResult
    static func pin(_ store: LocalNoteDatabase, noteId: String, at date: Date = now) throws -> String {
        try store.enqueue(.pin, entityType: .note, entityId: noteId, payload: #"{"pinned":true}"#, at: date)
    }

    /// Sets queue columns directly, as an old or retried entry would have them.
    static func setEntry(_ store: LocalNoteDatabase, _ mutationId: String, retryCount: Int? = nil, createdAt: Date? = nil, lastAttemptAt: Date? = nil, status: String? = nil) throws {
        try store.queue.write { db in
            if let retryCount {
                try db.execute(sql: "UPDATE syncQueue SET retryCount = ? WHERE clientMutationId = ?", arguments: [retryCount, mutationId])
            }
            if let createdAt {
                try db.execute(sql: "UPDATE syncQueue SET createdAt = ? WHERE clientMutationId = ?", arguments: [LocalNoteDatabase.milliseconds(createdAt), mutationId])
            }
            if let lastAttemptAt {
                try db.execute(sql: "UPDATE syncQueue SET lastAttemptAt = ? WHERE clientMutationId = ?", arguments: [LocalNoteDatabase.milliseconds(lastAttemptAt), mutationId])
            }
            if let status {
                try db.execute(sql: "UPDATE syncQueue SET status = ?, blockedAt = ? WHERE clientMutationId = ?", arguments: [status, status == "blocked" ? 1 : nil, mutationId])
            }
        }
    }

    static func entry(_ store: LocalNoteDatabase, _ mutationId: String) throws -> QueueEntryRow? {
        try store.queueEntries().first { $0.clientMutationId == mutationId }
    }

    static func mutationId(ofOnlyEntryFor entityId: String, in store: LocalNoteDatabase) throws -> String {
        let matches = try store.queueEntries().filter { $0.entityId == entityId }
        precondition(matches.count == 1)
        return matches[0].clientMutationId
    }

    static func row(_ id: Int64, _ type: QueueEntityType, _ entityId: String, _ operation: QueueOperation) -> QueueEntryRow {
        QueueEntryRow(id: id, operation: operation.rawValue, entityType: type.rawValue, entityId: entityId, createdAt: id)
    }
}

/// A small seeded generator, so a random test fails the same way twice.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
