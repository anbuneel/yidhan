#if DEBUG
import Foundation
import YidhanCore
import YidhanStore

/// A notes server held in memory, for the sync self-check and gallery (168-5). It
/// answers the requests `ServerSyncTransport` and `SyncPuller` make, with the database's
/// rules that matter to them: `updated_at` set by the server on every write, an update
/// filtered on the `updated_at` it was based on, and one row per id. It opens no socket
/// and makes no request. Tags and links follow the database too (172-1): one name per
/// user, and a link needs its note and tag and goes when either goes.
final class InMemorySyncServer: NoteWriteServer, NotePullServer, NoteLinkReader, @unchecked Sendable {
    let userId: LowercaseUUID
    private let lock = NSLock()
    private var rows: [String: ServerNoteRow] = [:]
    private var tagRows: [String: ServerTagVersion] = [:]
    private var linkRows: Set<LinkKey> = []
    /// Each tag and link write, as `METHOD table`: to check order and count.
    private(set) var tagWrites: [String] = []
    private var tick = 0
    private var offline = false
    private var refusing = false
    private(set) var writes = 0
    private(set) var requests = 0
    /// Each note write, by note id: to check that a write lands once.
    private(set) var writtenIds: [String] = []
    var schemaVersion = SchemaGuard.requiredVersion
    /// Each notes read waits this long first, so a pull-to-refresh spinner can be seen.
    var pullDelay: Duration? {
        get { lock.withLock { slowPull } }
        set { lock.withLock { slowPull = newValue } }
    }
    private var slowPull: Duration?
    private var gates: [Gate.Kind: Gate] = [:]

    /// Holds the next request of a kind until the check opens it.
    func hold(_ kind: Gate.Kind) -> Gate {
        let gate = Gate()
        lock.withLock { gates[kind] = gate }
        return gate
    }

    private func pass(_ kind: Gate.Kind) async {
        let gate = lock.withLock { gates.removeValue(forKey: kind) }
        await gate?.wait()
    }

    init(userId: LowercaseUUID) {
        self.userId = userId
    }

    // MARK: Knobs

    var isOffline: Bool {
        get { lock.withLock { offline } }
        set { lock.withLock { offline = newValue } }
    }

    /// Every write is refused as row-level security refuses it (`42501`): the entry
    /// blocks at once. For "Retry blocked changes".
    var refusesWrites: Bool {
        get { lock.withLock { refusing } }
        set { lock.withLock { refusing = newValue } }
    }

    var requestCount: Int { lock.withLock { requests } }
    var writeCount: Int { lock.withLock { writes } }
    var noteWrites: [String] { lock.withLock { writtenIds } }

    func row(_ id: String) -> ServerNoteRow? { lock.withLock { rows[id] } }

    /// Another device changed the row's metadata (a pin, a trash): a new `updated_at`.
    func replace(_ row: ServerNoteRow) {
        lock.withLock {
            var row = row
            row.updatedAt = nextStamp()
            rows[row.id] = row
        }
    }
    func tagRow(_ id: String) -> ServerTagVersion? { lock.withLock { tagRows[id] } }
    func hasLink(noteId: String, tagId: String) -> Bool { lock.withLock { linkRows.contains(LinkKey(noteId: noteId, tagId: tagId)) } }
    var linkCount: Int { lock.withLock { linkRows.count } }
    var tagAndLinkWrites: [String] { lock.withLock { tagWrites } }

    /// Another device saves `title` and `html` for `id`, under `keys`. Returns the row.
    @discardableResult
    func otherDeviceSaves(_ id: String, title: String, html: String, keys: MasterKey) throws -> ServerNoteRow {
        let sealed = try NoteCipher.encrypt(ValidatedNote(title: title, content: html), noteId: LowercaseUUID(id)!, userId: userId, keys: keys)
        return lock.withLock {
            let stamp = nextStamp()
            var row = rows[id] ?? ServerNoteRow(id: id, userId: userId.value, createdAt: stamp)
            row.encryptedPayload = sealed.ciphertext
            row.encryptionIv = sealed.iv
            row.encryptionVersion = sealed.version
            row.contentHash = sealed.contentHash
            row.updatedAt = stamp
            row.displayUpdatedAt = stamp
            rows[id] = row
            return row
        }
    }

    private func nextStamp() -> String {
        tick += 1
        return String(format: "2026-12-14T03:%02d:%02d.%06d+00:00", (tick / 60) % 60, tick % 60, 100_000 + tick * 7)
    }

    private func enter(write: Bool = false) throws {
        try lock.withLock {
            requests += 1
            if offline { throw SyncFailure.transport(URLError(.notConnectedToInternet)) }
            if write, refusing {
                throw SyncFailure.server(status: 403, code: "42501", message: "new row violates row-level security policy")
            }
            if write { writes += 1 }
        }
    }

    private static func apply(_ body: WriteBody, to row: inout ServerNoteRow) {
        for (key, value) in body.fields {
            let string: String? = if case .string(let text) = value { text } else { nil }
            switch key {
            case "encrypted_payload": row.encryptedPayload = string
            case "encryption_iv": row.encryptionIv = string
            case "encryption_version": if case .integer(let number) = value { row.encryptionVersion = number }
            case "content_hash": row.contentHash = string
            case "pinned": if case .bool(let flag) = value { row.pinned = flag }
            case "deleted_at": row.deletedAt = string
            case "created_at": row.createdAt = string
            case "display_updated_at": row.displayUpdatedAt = string
            case "title": row.title = string
            case "content": row.content = string
            default: break
            }
        }
    }

    // MARK: NoteWriteServer

    func noteStamp(id: String) async throws -> ServerNoteStamp? {
        try enter()
        return lock.withLock { rows[id].map { ServerNoteStamp(id: $0.id, updatedAt: $0.updatedAt ?? "", contentHash: $0.contentHash) } }
    }

    func noteUpdatedAt(id: String) async throws -> String? {
        try enter()
        return lock.withLock { rows[id]?.updatedAt }
    }

    func note(id: String) async throws -> ServerNoteRow? {
        try enter()
        return lock.withLock { rows[id] }
    }

    func insertNote(_ body: WriteBody) async throws -> ServerNoteRow? {
        try enter(write: true)
        await pass(.write)
        return try lock.withLock {
            guard case .string(let id)? = body["id"] else { throw SyncFailure.refused("no id") }
            if rows[id] != nil { throw SyncFailure(code: "23505", message: "duplicate key") }
            var row = ServerNoteRow(id: id, userId: userId.value)
            Self.apply(body, to: &row)
            row.updatedAt = nextStamp()
            rows[id] = row
            writtenIds.append(id)
            return row
        }
    }

    func insertRebuiltNote(_ body: WriteBody) async throws -> String? {
        try await insertNote(body)?.updatedAt
    }

    func updateNote(id: String, _ body: WriteBody, matchingUpdatedAt: String?) async throws -> ServerNoteRow? {
        try enter(write: true)
        await pass(.write)
        return lock.withLock {
            guard var row = rows[id] else { return nil }
            if let matchingUpdatedAt, row.updatedAt != matchingUpdatedAt { return nil }
            Self.apply(body, to: &row)
            row.updatedAt = nextStamp()
            rows[id] = row
            writtenIds.append(id)
            return row
        }
    }

    func patchNote(id: String, _ body: WriteBody, select columns: String) async throws -> String? {
        try await updateNote(id: id, body, matchingUpdatedAt: nil)?.updatedAt
    }

    func deleteNote(id: String) async throws {
        try enter(write: true)
        lock.withLock {
            if rows.removeValue(forKey: id) != nil { writtenIds.append(id) }
            linkRows = linkRows.filter { $0.noteId != id }
        }
    }

    // Tags and links. The database's unique `(user_id, name)` and the links' foreign keys,
    // with their cascades.

    func tagStamp(id: String) async throws -> ServerTagVersion? {
        try enter()
        return lock.withLock { tagRows[id].map { ServerTagVersion(id: $0.id, createdAt: $0.createdAt, updatedAt: $0.updatedAt) } }
    }

    func tag(named name: String) async throws -> ServerTagVersion? {
        try enter()
        return lock.withLock { tagRows.values.first { $0.name == name } }
    }

    func insertTag(_ body: WriteBody) async throws -> ServerTagVersion? {
        try enter(write: true)
        return try lock.withLock {
            guard case .string(let id)? = body["id"], case .string(let name)? = body["name"] else { throw SyncFailure.refused("no id or name") }
            if tagRows[id] != nil || tagRows.values.contains(where: { $0.name == name }) {
                throw SyncFailure(code: "23505", message: "duplicate key")
            }
            let stamp = nextStamp()
            let color: String? = if case .string(let text)? = body["color"] { text } else { "stone" }
            let row = ServerTagVersion(id: id, name: name, color: color, createdAt: stamp, updatedAt: stamp)
            tagRows[id] = row
            tagWrites.append("POST tags")
            return row
        }
    }

    func updateTag(id: String, _ body: WriteBody) async throws -> ServerTagVersion? {
        try enter(write: true)
        return try lock.withLock {
            guard var row = tagRows[id] else { return nil }
            if case .string(let name)? = body["name"] {
                if tagRows.values.contains(where: { $0.id != id && $0.name == name }) { throw SyncFailure(code: "23505", message: "duplicate key") }
                row.name = name
            }
            if case .string(let color)? = body["color"] { row.color = color }
            row.updatedAt = nextStamp()
            tagRows[id] = row
            tagWrites.append("PATCH tags")
            return row
        }
    }

    func deleteTag(id: String) async throws {
        try enter(write: true)
        lock.withLock {
            tagRows.removeValue(forKey: id)
            linkRows = linkRows.filter { $0.tagId != id }
            tagWrites.append("DELETE tags")
        }
    }

    func insertNoteTag(noteId: String, tagId: String) async throws {
        try enter(write: true)
        try lock.withLock {
            guard rows[noteId] != nil, tagRows[tagId] != nil else { throw SyncFailure(code: "23503", message: "foreign key") }
            let key = LinkKey(noteId: noteId, tagId: tagId)
            if linkRows.contains(key) { throw SyncFailure(code: "23505", message: "duplicate key") }
            linkRows.insert(key)
            tagWrites.append("POST note_tags")
        }
    }

    func deleteNoteTag(noteId: String, tagId: String) async throws {
        try enter(write: true)
        lock.withLock {
            linkRows.remove(LinkKey(noteId: noteId, tagId: tagId))
            tagWrites.append("DELETE note_tags")
        }
    }

    private struct LinkKey: Hashable {
        let noteId: String
        let tagId: String
    }

    // MARK: NotePullServer

    func notesPage(updatedAfter: String?, after: PullPageKey?, limit: Int) async throws -> [ServerNoteRow] {
        try enter()
        if let delay = pullDelay { try? await Task.sleep(for: delay) }
        await pass(.pull)
        return lock.withLock {
            rows.values
                .filter { row in
                    let stamp = row.updatedAt ?? ""
                    if let after { return (stamp, row.id) > (after.updatedAt, after.id) }
                    if let updatedAfter { return stamp > updatedAfter }
                    return true
                }
                .sorted { ($0.updatedAt ?? "", $0.id) < ($1.updatedAt ?? "", $1.id) }
                .prefix(limit)
                .map { $0 }
        }
    }

    func noteIdsPage(afterId: String?, limit: Int) async throws -> [String] {
        try enter()
        return lock.withLock { rows.keys.filter { afterId == nil || $0 > afterId! }.sorted().prefix(limit).map { $0 } }
    }

    func tagsPage(updatedAfter: String?, after: PullPageKey?, limit: Int) async throws -> [ServerTagVersion] {
        try enter()
        return lock.withLock {
            tagRows.values
                .filter { row in
                    let stamp = row.updatedAt ?? ""
                    if let after { return (stamp, row.id) > (after.updatedAt, after.id) }
                    if let updatedAfter { return stamp > updatedAfter }
                    return true
                }
                .sorted { ($0.updatedAt ?? "", $0.id) < ($1.updatedAt ?? "", $1.id) }
                .prefix(limit)
                .map { $0 }
        }
    }

    func tagsPageById(afterId: String?, limit: Int) async throws -> [ServerTagVersion] {
        try enter()
        return lock.withLock { tagRows.values.filter { afterId == nil || $0.id > afterId! }.sorted { $0.id < $1.id }.prefix(limit).map { $0 } }
    }

    func tagIdsPage(afterId: String?, limit: Int) async throws -> [String] {
        try enter()
        return lock.withLock { tagRows.keys.filter { afterId == nil || $0 > afterId! }.sorted().prefix(limit).map { $0 } }
    }

    func noteTagsPage(after: ServerNoteTagRow?, limit: Int) async throws -> [ServerNoteTagRow] {
        try enter()
        return lock.withLock {
            linkRows
                .filter { link in after.map { (link.noteId, link.tagId) > ($0.noteId, $0.tagId) } ?? true }
                .sorted { ($0.noteId, $0.tagId) < ($1.noteId, $1.tagId) }
                .prefix(limit)
                .map { ServerNoteTagRow(noteId: $0.noteId, tagId: $0.tagId) }
        }
    }

    // MARK: NoteLinkReader

    func noteTagsPage(forNote noteId: String, afterTagId: String?, limit: Int) async throws -> [ServerNoteTagRow] {
        try enter()
        return lock.withLock {
            linkRows
                .filter { $0.noteId == noteId && (afterTagId == nil || $0.tagId > afterTagId!) }
                .sorted { $0.tagId < $1.tagId }
                .prefix(limit)
                .map { ServerNoteTagRow(noteId: $0.noteId, tagId: $0.tagId) }
        }
    }

    // MARK: Schema

    func readSchemaVersion() async -> SchemaVersionRead {
        do { try enter() } catch { return .offline }
        return .version(lock.withLock { schemaVersion })
    }
}

/// A request held until the self-check opens it: counted when it arrives, applied and
/// answered after.
final class Gate: @unchecked Sendable {
    enum Kind { case pull, write }
    private let lock = NSLock()
    private var isOpen = false
    private var hasArrived = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var arrivals: [CheckedContinuation<Void, Never>] = []

    fileprivate func wait() async {
        let arrived: [CheckedContinuation<Void, Never>] = lock.withLock {
            hasArrived = true
            defer { arrivals = [] }
            return arrivals
        }
        arrived.forEach { $0.resume() }
        await withCheckedContinuation { continuation in
            let resumeNow = lock.withLock {
                if isOpen { return true }
                waiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func untilArrived() async {
        await withCheckedContinuation { continuation in
            let now = lock.withLock {
                if hasArrived { return true }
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

/// A realtime source the self-check drives by hand. No socket.
final class InMemoryRealtime: RealtimeSource, @unchecked Sendable {
    let userId: LowercaseUUID
    private let lock = NSLock()
    private var handler: (@Sendable (RealtimeEvent) -> Void)?
    private(set) var subscribes = 0
    private var attempts = 0
    private var failing = false

    init(userId: LowercaseUUID) {
        self.userId = userId
    }

    var isOpen: Bool { lock.withLock { handler != nil } }
    var subscribeCount: Int { lock.withLock { subscribes } }
    /// Every subscribe asked for, failed ones too.
    var attemptCount: Int { lock.withLock { attempts } }
    /// Every subscribe fails as a refused socket does, while set.
    var failsSubscribe: Bool {
        get { lock.withLock { failing } }
        set { lock.withLock { failing = newValue } }
    }

    func subscribe(_ handler: @escaping @Sendable (RealtimeEvent) -> Void) async throws -> any RealtimeHandle {
        try lock.withLock {
            attempts += 1
            if failing { throw SyncFailure.transport(URLError(.cannotConnectToHost)) }
            subscribes += 1
            self.handler = handler
        }
        return Handle(source: self)
    }

    func send(_ event: RealtimeEvent) {
        let handler = lock.withLock { self.handler }
        handler?(event)
    }

    fileprivate func close() { lock.withLock { handler = nil } }

    private struct Handle: RealtimeHandle {
        let source: InMemoryRealtime
        func cancel() async { source.close() }
    }
}

/// A network watch the self-check drives by hand.
final class ManualReachability: NetworkReachability, @unchecked Sendable {
    private let lock = NSLock()
    private var onChange: (@Sendable (Bool) -> Void)?

    func start(_ onChange: @escaping @Sendable (Bool) -> Void) { lock.withLock { self.onChange = onChange } }
    func stop() { lock.withLock { onChange = nil } }

    func report(_ online: Bool) {
        let onChange = lock.withLock { self.onChange }
        onChange?(online)
    }
}
#endif
