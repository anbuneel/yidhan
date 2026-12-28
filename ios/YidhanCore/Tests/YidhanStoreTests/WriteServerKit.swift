import Foundation
import GRDB
import Supabase
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// The fake server the sync write tests run against (168-2). Nothing here reaches the
// network: every request the real supabase-swift client and `SupabaseNoteWriteServer`
// send goes through `WriteRecordingURLProtocol` to the `FakeWriteServer` registered for
// its host, and any other host is refused.
//
// `FakeWriteServer` is the Supabase auth endpoints sign-in needs, and a PostgREST over
// three tables in memory with the server's rules: row-level security by token, the
// notes CHECK constraint, `UNIQUE(user_id, name)` on tags, primary keys, the note_tags
// foreign keys and cascades, and the `updated_at` and `display_updated_at` triggers. It
// compares an `updated_at` filter as a string, so a filter that does not send back the
// exact bytes it read matches nothing.
//
// Every id, email, password and ciphertext here is fake.

/// One request as it went out.
struct WriteRequest: Sendable {
    let method: String
    let path: String
    /// The query string as sent, still percent-encoded.
    let rawQuery: String
    /// Decoded as PostgREST decodes it: `+` is a space.
    let query: [(String, String)]
    let headers: [String: String]
    let body: Data

    func header(_ name: String) -> String? {
        headers.first { $0.key.lowercased() == name.lowercased() }?.value
    }

    var token: String? { header("Authorization")?.replacingOccurrences(of: "Bearer ", with: "") }
    var isRest: Bool { path.hasPrefix("/rest/v1/") }
    /// The read of the account's key records.
    var isAccountRead: Bool { method == "GET" && table == "account_vaults" }
    var table: String { String(path.dropFirst("/rest/v1/".count)) }
    var bodyObject: [String: Any]? { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] }

    func value(_ name: String) -> String? { query.first { $0.0 == name }?.1 }

    /// `METHOD table?query [Prefer] [Accept] {body keys}`, with ids swapped for names.
    func line(_ names: [String: String]) -> String {
        var text = "\(method) \(table)"
        if !rawQuery.isEmpty { text += "?\(rawQuery)" }
        if let prefer = header("Prefer") { text += " Prefer:\(prefer)" }
        if header("Accept") == "application/vnd.pgrst.object+json" { text += " Accept:object" }
        if let keys = bodyObject?.keys.sorted(), !keys.isEmpty { text += " {\(keys.joined(separator: ","))}" }
        for (id, name) in names { text = text.replacingOccurrences(of: id, with: name) }
        return text
    }
}

/// supabase-swift's session storage, in memory.
final class MemoryAuthStorage: AuthLocalStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    func store(key: String, value: Data) throws { lock.withLock { items[key] = value } }
    func retrieve(key: String) throws -> Data? { lock.withLock { items[key] } }
    func remove(key: String) throws { _ = lock.withLock { items.removeValue(forKey: key) } }
}

/// A reply held back until the test opens it. The server has already applied the write.
final class HeldWriteReply: @unchecked Sendable {
    private let lock = NSLock()
    private var release: (() -> Void)?
    private var isOpen = false
    private var watchers: [CheckedContinuation<Void, Never>] = []

    func hold(_ work: @escaping () -> Void) {
        let (runNow, waiting): (Bool, [CheckedContinuation<Void, Never>]) = lock.withLock {
            if isOpen { return (true, []) }
            release = work
            defer { watchers = [] }
            return (false, watchers)
        }
        waiting.forEach { $0.resume() }
        if runNow { work() }
    }

    func untilArrived() async {
        await withCheckedContinuation { continuation in
            let arrived = lock.withLock {
                if release != nil { return true }
                watchers.append(continuation)
                return false
            }
            if arrived { continuation.resume() }
        }
    }

    func open() {
        let work: (() -> Void)? = lock.withLock {
            isOpen = true
            defer { release = nil }
            return release
        }
        work?()
    }
}

/// Routes each request to the fake server for its host.
final class WriteRecordingURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var servers: [String: FakeWriteServer] = [:]
    private let stateLock = NSLock()
    private var stopped = false

    static func register(_ server: FakeWriteServer) { lock.withLock { servers[server.host] = server } }
    static func unregister(_ host: String) { _ = lock.withLock { servers.removeValue(forKey: host) } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host(), let server = Self.lock.withLock({ Self.servers[host] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let rawQuery = components?.percentEncodedQuery ?? ""
        let recorded = WriteRequest(
            method: request.httpMethod ?? "GET",
            path: url.path(),
            rawQuery: rawQuery,
            query: Self.decodeQuery(rawQuery),
            headers: request.allHTTPHeaderFields ?? [:],
            body: Self.body(of: request)
        )
        let (reply, held) = server.handle(recorded)
        if let held {
            nonisolated(unsafe) let runLoop = CFRunLoopGetCurrent()
            held.hold { [self] in
                CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { self.deliver(reply, for: url) }
                CFRunLoopWakeUp(runLoop)
            }
            return
        }
        deliver(reply, for: url)
    }

    override func stopLoading() {
        stateLock.withLock { stopped = true }
    }

    private func deliver(_ reply: FakeWriteServer.Reply, for url: URL) {
        guard !stateLock.withLock({ stopped }) else { return }
        switch reply {
        case .failure(let error):
            client?.urlProtocol(self, didFailWithError: error)
        case .response(let status, let data):
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [
                "Content-Type": "application/json",
                "X-Supabase-Api-Version": "2024-01-01",
            ])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    /// PostgREST's reading: `+` is a space, then percent-decoding.
    static func decodeQuery(_ raw: String) -> [(String, String)] {
        guard !raw.isEmpty else { return [] }
        return raw.split(separator: "&").map { pair in
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            func decode(_ text: String) -> String {
                text.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? text
            }
            return (decode(parts[0]), parts.count > 1 ? decode(parts[1]) : "")
        }
    }

    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

/// The fake Supabase: auth plus a PostgREST over notes, tags and note_tags.
final class FakeWriteServer: @unchecked Sendable {
    enum Reply {
        case response(status: Int, data: Data)
        case failure(URLError)

        static func json(_ status: Int, _ object: Any) -> Reply {
            .response(status: status, data: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]))
        }

        static func pgError(_ status: Int, code: String, message: String, details: String? = nil) -> Reply {
            .json(status, ["code": code, "message": message, "details": details.map { $0 as Any } ?? NSNull(), "hint": NSNull()])
        }

        static var zeroRows: Reply {
            .pgError(406, code: "PGRST116", message: "JSON object requested, multiple (or no) rows returned", details: "The result contains 0 rows")
        }
    }

    struct NoteRow: Equatable {
        var userId: String
        var id: String
        var title = ""
        var content = ""
        var pinned = false
        var deletedAt: String?
        var createdAt: String
        var displayUpdatedAt: String?
        var updatedAt: String
        var encryptedPayload: String
        var encryptionIv: String
        var encryptionVersion: Int
        var contentHash: String

        var json: [String: Any] {
            [
                "id": id, "user_id": userId, "title": title, "content": content, "pinned": pinned,
                "deleted_at": deletedAt.map { $0 as Any } ?? NSNull(), "created_at": createdAt,
                "display_updated_at": displayUpdatedAt.map { $0 as Any } ?? NSNull(), "updated_at": updatedAt,
                "encrypted_payload": encryptedPayload, "encryption_iv": encryptionIv,
                "encryption_version": encryptionVersion, "content_hash": contentHash,
            ]
        }
    }

    struct TagRow: Equatable {
        var userId: String
        var id: String
        var name: String
        var color: String
        var createdAt: String
        var updatedAt: String

        var json: [String: Any] {
            ["id": id, "user_id": userId, "name": name, "color": color, "created_at": createdAt, "updated_at": updatedAt]
        }
    }

    struct Link: Hashable {
        let userId: String
        let noteId: String
        let tagId: String
    }

    let host = "write-\(UUID().uuidString.prefix(8).lowercased()).example.test"
    private let lock = NSLock()
    private var accounts: [String: (password: String, userId: String)] = [:]
    private var accessTokens: [String: String] = [:]
    private var refreshTokens: [String: String] = [:]
    private var log: [WriteRequest] = []
    private var violationLog: [String] = []

    private(set) var notesById: [String: NoteRow] = [:]
    private(set) var tagsById: [String: TagRow] = [:]
    private(set) var links: Set<Link> = []
    /// `note_shares` (172-3).
    let shares = FakeShareTable()

    private var tick = 0
    /// The zone the fake's timestamps carry. Postgres sends the session's zone.
    var offset = "+00:00"

    // Knobs.
    /// The next this many writes that return a row apply, then answer zero rows, as when
    /// row-level security filters the returned row.
    var hideNextReturnedRows = 0
    /// Note updates match no row, as when row-level security refuses the update.
    var updatesMatchNothing = false
    /// Run before each request is handled, with the lock free.
    var beforeHandling: ((WriteRequest) -> Void)?
    /// No request gets an answer.
    var isDown = false
    /// The read of the account answers with an error, and everything else works.
    var accountFails = false
    /// `account_vaults`, by user id. Read only: the row's own rules are in
    /// `FakeSupabaseServer`.
    var vaults: [String: [String: JSONValue]] = [:]
    /// A `gt.` filter on `tags.updated_at` answers `42703`, as before that column existed.
    var tagsHaveNoUpdatedAt = false
    /// `schema_version`'s one row (168-5). Nil: the table is missing (`PGRST205`).
    var schemaVersion: Int? = 2
    /// `schema_version.min_ios_version` (P2 PR 3). Nil: the column is missing (`42703`).
    var minIosVersion: Int? = 1
    /// One-shot replies for the first request each matcher accepts.
    private var scripted: [(matches: (WriteRequest) -> Bool, reply: Reply)] = []
    /// One-shot holds.
    private var holds: [(matches: (WriteRequest) -> Bool, held: HeldWriteReply)] = []

    init() {
        WriteRecordingURLProtocol.register(self)
    }

    deinit {
        WriteRecordingURLProtocol.unregister(host)
    }

    var configuration: SupabaseConfiguration { SupabaseConfiguration(host: host, anonKey: "fake-anon-key")! }

    func urlSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WriteRecordingURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    func add(email: String, password: String, userId: LowercaseUUID) {
        lock.withLock { accounts[email] = (password, userId.value) }
    }

    var requests: [WriteRequest] { lock.withLock { log } }
    /// Without the reads of the account.
    var restRequests: [WriteRequest] { requests.filter { $0.isRest && !$0.isAccountRead } }
    var violations: [String] { lock.withLock { violationLog } }
    var notes: [NoteRow] { lock.withLock { Array(notesById.values) } }
    var tags: [TagRow] { lock.withLock { Array(tagsById.values) } }
    var noteTags: Set<Link> { lock.withLock { links } }

    func note(_ id: String) -> NoteRow? { lock.withLock { notesById[id] } }

    func lines(_ names: [String: String]) -> [String] { restRequests.map { $0.line(names) } }

    func clearLog() { lock.withLock { log = [] } }

    func script(_ reply: Reply, when matches: @escaping (WriteRequest) -> Bool) {
        lock.withLock { scripted.append((matches, reply)) }
    }

    func hold(when matches: @escaping (WriteRequest) -> Bool) -> HeldWriteReply {
        let held = HeldWriteReply()
        lock.withLock { holds.append((matches, held)) }
        return held
    }

    /// Ends every session of the user, as a sign-out elsewhere would.
    func revokeAll(userId: LowercaseUUID) {
        lock.withLock {
            accessTokens = accessTokens.filter { $0.value != userId.value }
            refreshTokens = refreshTokens.filter { $0.value != userId.value }
        }
    }

    /// Makes one access token stop working, as an expired one would.
    func expire(token: String) {
        _ = lock.withLock { accessTokens.removeValue(forKey: token) }
    }

    func nextStamp() -> String {
        lock.withLock { stampLocked() }
    }

    private func stampLocked() -> String {
        tick += 1
        return String(format: "2026-12-14T03:%02d:%02d.%06d%@", (tick / 60) % 60, tick % 60, 100_000 + tick * 7, offset)
    }

    // MARK: Direct changes, as another device or the database would make them

    func put(_ row: NoteRow) { lock.withLock { notesById[row.id] = row } }

    /// Another device writes: new words, a new `updated_at`.
    func otherDeviceEdits(_ id: String, hash: String = "other-device-hash", payload: String = "b3RoZXItZGV2aWNlLWNpcGhlcnRleHQ=") {
        lock.withLock {
            guard var row = notesById[id] else { return }
            row.contentHash = hash
            row.encryptedPayload = payload
            row.updatedAt = stampLocked()
            row.displayUpdatedAt = row.updatedAt
            notesById[id] = row
        }
    }

    /// Another device pins: metadata only.
    func otherDevicePins(_ id: String) {
        lock.withLock {
            guard var row = notesById[id] else { return }
            row.pinned.toggle()
            row.updatedAt = stampLocked()
            row.displayUpdatedAt = row.updatedAt
            notesById[id] = row
        }
    }

    /// A hard delete on another device, with the cascade.
    func otherDeviceDeletes(_ id: String) {
        lock.withLock {
            notesById[id] = nil
            links = links.filter { $0.noteId != id }
        }
    }

    /// A tag deleted on another device, with the cascade to its links.
    func otherDeviceDeletesTag(_ id: String) {
        lock.withLock {
            tagsById[id] = nil
            links = links.filter { $0.tagId != id }
        }
    }

    func putTag(_ row: TagRow) { lock.withLock { tagsById[row.id] = row } }

    func putLink(_ link: Link) { lock.withLock { _ = links.insert(link) } }

    func removeLink(_ link: Link) { lock.withLock { _ = links.remove(link) } }

    // MARK: Handling

    func handle(_ request: WriteRequest) -> (Reply, HeldWriteReply?) {
        beforeHandling?(request)
        return lock.withLock {
            log.append(request)
            if isDown || (accountFails && request.isAccountRead) {
                return (isDown ? .failure(URLError(.notConnectedToInternet)) : .json(500, ["msg": "fake"]), nil)
            }
            if request.isAccountRead, let token = request.token, let userId = accessTokens[token] {
                let row = vaults[userId].map { JSONValue.object(["user_id": .string(userId), "data": .object($0), "revision": .integer(1)]) }
                return (.response(status: 200, data: try! JSONEncoder().encode([row].compactMap(\.self))), nil)
            }
            // `user_metadata` has the marker for older apps, so the app writes none.
            if request.path == "/auth/v1/user", request.method == "GET", let token = request.token, let userId = accessTokens[token] {
                return (.response(status: 200, data: try! JSONEncoder().encode(JSONValue.object([
                    "id": .string(userId), "user_metadata": .object(MovedMarker.fields),
                ]))), nil)
            }
            checkBody(request)
            let held: HeldWriteReply? = {
                guard let index = holds.firstIndex(where: { $0.matches(request) }) else { return nil }
                return holds.remove(at: index).held
            }()
            if let index = scripted.firstIndex(where: { $0.matches(request) }) {
                return (scripted.remove(at: index).reply, held)
            }
            return (route(request), held)
        }
    }

    /// No write body carries a column the client must not send.
    private func checkBody(_ request: WriteRequest) {
        guard request.isRest, let body = request.bodyObject else { return }
        for forbidden in ["user_id", "updated_at"] where body[forbidden] != nil {
            violationLog.append("\(request.method) \(request.table) sent \(forbidden)")
        }
        if request.table == "notes" {
            if let title = body["title"], title as? String != "" { violationLog.append("notes body has a title") }
            if let content = body["content"], content as? String != "" { violationLog.append("notes body has content") }
            for key in body.keys where !Self.noteColumns.contains(key) {
                violationLog.append("notes body has \(key)")
            }
        }
        if request.table == "tags" {
            for key in body.keys where !["id", "name", "color"].contains(key) { violationLog.append("tags body has \(key)") }
        }
        if request.table == "note_tags" {
            for key in body.keys where !["note_id", "tag_id"].contains(key) { violationLog.append("note_tags body has \(key)") }
        }
    }

    static let noteColumns: Set<String> = [
        "id", "title", "content", "pinned", "deleted_at", "created_at", "display_updated_at",
        "encrypted_payload", "encryption_iv", "encryption_version", "content_hash",
    ]

    private func route(_ request: WriteRequest) -> Reply {
        switch (request.method, request.path) {
        case ("POST", "/auth/v1/token"):
            return token(request)
        case ("POST", "/auth/v1/logout"):
            if let token = request.token, let userId = accessTokens.removeValue(forKey: token), request.value("scope") != "local" {
                accessTokens = accessTokens.filter { $0.value != userId }
                refreshTokens = refreshTokens.filter { $0.value != userId }
            }
            return .response(status: 204, data: Data())
        default:
            break
        }
        guard request.isRest else { return .json(404, ["msg": "not found"]) }
        guard let token = request.token, let userId = accessTokens[token] else {
            return .pgError(401, code: "PGRST301", message: "JWT expired")
        }
        if request.table == "note_shares" {
            return shares.handle(request, userId: userId, noteOwner: { notesById[$0]?.userId })
        }
        switch (request.method, request.table) {
        case ("GET", _): return read(request, userId: userId)
        case ("POST", "notes"): return insertNote(request, userId: userId)
        case ("PATCH", "notes"): return updateNote(request, userId: userId)
        case ("DELETE", "notes"):
            let id = filter(request, "id")
            if let row = notesById[id ?? ""], row.userId == userId {
                notesById[row.id] = nil
                links = links.filter { $0.noteId != row.id }
            }
            return .response(status: 204, data: Data())
        case ("POST", "tags"): return insertTag(request, userId: userId)
        case ("PATCH", "tags"): return updateTag(request, userId: userId)
        case ("DELETE", "tags"):
            let id = filter(request, "id")
            if let row = tagsById[id ?? ""], row.userId == userId {
                tagsById[row.id] = nil
                links = links.filter { $0.tagId != row.id }
            }
            return .response(status: 204, data: Data())
        case ("POST", "note_tags"): return insertLink(request, userId: userId)
        case ("DELETE", "note_tags"):
            guard let noteId = filter(request, "note_id"), let tagId = filter(request, "tag_id") else {
                return .pgError(400, code: "21000", message: "DELETE requires a WHERE clause")
            }
            links.remove(Link(userId: userId, noteId: noteId, tagId: tagId))
            return .response(status: 204, data: Data())
        default:
            return .pgError(404, code: "PGRST205", message: "unknown table")
        }
    }

    /// Microseconds since 1970 for a timestamp with a zone, as Postgres compares them.
    static func microseconds(_ text: String) -> Int64? {
        guard let ms = ServerTimestamp.milliseconds(text) else { return nil }
        var extra: Int64 = 0
        if let dot = text.firstIndex(of: ".") {
            let digits = text[text.index(after: dot)...].prefix { $0.isNumber }
            let micro = Array(digits.dropFirst(3).prefix(3))
            extra = Int64(String(micro + Array(repeating: "0", count: 3 - micro.count))) ?? 0
        }
        return ms * 1000 + extra
    }

    private func filter(_ request: WriteRequest, _ column: String) -> String? {
        guard let value = request.value(column), value.hasPrefix("eq.") else { return nil }
        return String(value.dropFirst(3))
    }

    private func project(_ row: [String: Any], _ select: String?) -> [String: Any] {
        guard let select, select != "*" else { return row }
        let columns = select.split(separator: ",").map(String.init)
        return row.filter { columns.contains($0.key) }
    }

    private func wantsObject(_ request: WriteRequest) -> Bool {
        request.header("Accept") == "application/vnd.pgrst.object+json"
    }

    /// A write's reply: the row when asked for, or nothing.
    private func writeReply(_ request: WriteRequest, row: [String: Any]?, created: Bool) -> Reply {
        guard request.value("select") != nil else { return .response(status: created ? 201 : 204, data: Data()) }
        let rows = row.map { [project($0, request.value("select"))] } ?? []
        if hideNextReturnedRows > 0, !rows.isEmpty {
            hideNextReturnedRows -= 1
            return wantsObject(request) ? .zeroRows : .json(200, [Any]())
        }
        if wantsObject(request) {
            guard let only = rows.first else { return .zeroRows }
            return .json(created ? 201 : 200, only)
        }
        return .json(created ? 201 : 200, rows)
    }

    private func read(_ request: WriteRequest, userId: String) -> Reply {
        var rows: [[String: Any]]
        switch request.table {
        case "schema_version":
            guard let schemaVersion else { return .pgError(404, code: "PGRST205", message: "Could not find the table 'public.schema_version' in the schema cache") }
            let select = request.query.first { $0.0 == "select" }?.1
            if select == "min_ios_version" {
                guard let minIosVersion else {
                    return .pgError(400, code: "42703", message: #"column schema_version.min_ios_version does not exist"#)
                }
                return .json(200, [["min_ios_version": minIosVersion]])
            }
            return .json(200, [["version": schemaVersion]])
        case "notes":
            rows = notesById.values.filter { $0.userId == userId }.sorted { $0.id < $1.id }.map(\.json)
        case "tags":
            rows = tagsById.values.filter { $0.userId == userId }.sorted { $0.id < $1.id }.map(\.json)
        case "note_tags":
            // Row-level security joins through the note and the tag (note_tags_select_own).
            rows = links.filter { $0.userId == userId }.map { ["note_id": $0.noteId, "tag_id": $0.tagId] }
        default:
            return .pgError(404, code: "PGRST205", message: "unknown table")
        }
        // 168-3: list reads. `order`, `offset` and `limit` as supabase-js sends them;
        // `gt.` on `id` compared as text and on a timestamp as a time to the
        // microsecond; the link scan's keyset `or=(note_id.gt.A,and(note_id.eq.A,tag_id.gt.B))`;
        // and the data reads' keyset `or=(updated_at.gt."T",and(updated_at.eq."T",id.gt.I))`,
        // with `updated_at` compared as a time.
        for (column, value) in request.query where !["select", "order", "offset", "limit"].contains(column) {
            if column == "or" {
                let parts = value.trimmingCharacters(in: CharacterSet(charactersIn: "()")).replacingOccurrences(of: "and(", with: "").replacingOccurrences(of: "\"", with: "").split(separator: ",").map(String.init)
                if parts.count == 3, parts[0].hasPrefix("updated_at.gt."), parts[1].hasPrefix("updated_at.eq."), parts[2].hasPrefix("id.gt.") {
                    if tagsHaveNoUpdatedAt, request.table == "tags" {
                        return .pgError(400, code: "42703", message: "column tags.updated_at does not exist")
                    }
                    guard let time = Self.microseconds(String(parts[0].dropFirst("updated_at.gt.".count))) else {
                        return .pgError(400, code: "22007", message: "invalid input syntax for type timestamp with time zone")
                    }
                    let id = String(parts[2].dropFirst("id.gt.".count))
                    rows = rows.filter {
                        let t = ($0["updated_at"] as? String).flatMap(Self.microseconds) ?? 0
                        return t > time || (t == time && ($0["id"] as? String ?? "") > id)
                    }
                    continue
                }
                guard parts.count == 3, parts[0].hasPrefix("note_id.gt."), parts[1].hasPrefix("note_id.eq."), parts[2].hasPrefix("tag_id.gt.") else {
                    return .pgError(400, code: "PGRST100", message: "unsupported or")
                }
                let note = String(parts[0].dropFirst("note_id.gt.".count)), tag = String(parts[2].dropFirst("tag_id.gt.".count))
                rows = rows.filter {
                    let n = $0["note_id"] as? String ?? "", t = $0["tag_id"] as? String ?? ""
                    return n > note || (n == note && t > tag)
                }
            } else if column == "id" || column == "tag_id", value.hasPrefix("gt.") {
                // 168-4: the per-note link read pages on `tag_id`, compared as text.
                let after = String(value.dropFirst(3))
                rows = rows.filter { ($0[column] as? String ?? "") > after }
            } else if value.hasPrefix("eq.") {
                let wanted = String(value.dropFirst(3))
                rows = rows.filter { "\($0[column] ?? "")" == wanted }
            } else if value.hasPrefix("gt.") {
                if tagsHaveNoUpdatedAt, request.table == "tags", column == "updated_at" {
                    return .pgError(400, code: "42703", message: "column tags.updated_at does not exist")
                }
                guard let after = Self.microseconds(String(value.dropFirst(3))) else {
                    return .pgError(400, code: "22007", message: "invalid input syntax for type timestamp with time zone")
                }
                rows = rows.filter { ($0[column] as? String).flatMap(Self.microseconds).map { $0 > after } ?? false }
            } else {
                return .pgError(400, code: "PGRST100", message: "unsupported filter")
            }
        }
        if let order = request.value("order") {
            let columns = order.split(separator: ",").map { String($0.split(separator: ".")[0]) }
            if tagsHaveNoUpdatedAt, request.table == "tags", columns.contains("updated_at") {
                return .pgError(400, code: "42703", message: "column tags.updated_at does not exist")
            }
            rows.sort { a, b in
                for column in columns {
                    if column == "updated_at" {
                        let x = (a[column] as? String).flatMap(Self.microseconds) ?? 0
                        let y = (b[column] as? String).flatMap(Self.microseconds) ?? 0
                        if x != y { return x < y }
                        continue
                    }
                    let x = "\(a[column] ?? "")", y = "\(b[column] ?? "")"
                    if x != y { return x < y }
                }
                return false
            }
        }
        if let offset = request.value("offset").flatMap(Int.init) { rows = Array(rows.dropFirst(offset)) }
        if let limit = request.value("limit").flatMap(Int.init) { rows = Array(rows.prefix(limit)) }
        let projected = rows.map { project($0, request.value("select")) }
        if wantsObject(request) {
            return projected.count == 1 ? .json(200, projected[0]) : .zeroRows
        }
        return .json(200, projected)
    }

    private func insertNote(_ request: WriteRequest, userId: String) -> Reply {
        guard let body = request.bodyObject, let id = body["id"] as? String else {
            return .pgError(400, code: "PGRST102", message: "bad body")
        }
        if notesById[id] != nil {
            return .pgError(409, code: "23505", message: "duplicate key value violates unique constraint \"notes_pkey\"")
        }
        let payload = body["encrypted_payload"] as? String ?? ""
        let iv = body["encryption_iv"] as? String ?? ""
        let hash = body["content_hash"] as? String ?? ""
        let title = body["title"] as? String ?? ""
        let content = body["content"] as? String ?? ""
        guard let version = body["encryption_version"] as? Int, title.isEmpty, content.isEmpty, !payload.isEmpty, !iv.isEmpty, !hash.isEmpty else {
            return .pgError(400, code: "23514", message: "new row violates check constraint \"notes_launch_encrypted_only\"")
        }
        let now = stampLocked()
        let row = NoteRow(
            userId: userId, id: id, title: title, content: content,
            pinned: body["pinned"] as? Bool ?? false,
            deletedAt: body["deleted_at"] as? String,
            createdAt: body["created_at"] as? String ?? now,
            displayUpdatedAt: body["display_updated_at"] as? String,
            // The client's value is never used: the database sets it.
            updatedAt: now,
            encryptedPayload: payload, encryptionIv: iv, encryptionVersion: version, contentHash: hash
        )
        notesById[id] = row
        return writeReply(request, row: row.json, created: true)
    }

    private func updateNote(_ request: WriteRequest, userId: String) -> Reply {
        guard let body = request.bodyObject else { return .pgError(400, code: "PGRST102", message: "bad body") }
        guard let id = filter(request, "id") else { return .pgError(400, code: "21000", message: "UPDATE requires a WHERE clause") }
        guard !updatesMatchNothing, var row = notesById[id], row.userId == userId else {
            return writeReply(request, row: nil, created: false)
        }
        if let wanted = request.value("updated_at") {
            guard wanted.hasPrefix("eq."), String(wanted.dropFirst(3)) == row.updatedAt else {
                return writeReply(request, row: nil, created: false)
            }
        }
        if let value = body["title"] as? String { row.title = value }
        if let value = body["content"] as? String { row.content = value }
        if let value = body["pinned"] as? Bool { row.pinned = value }
        if body.keys.contains("deleted_at") { row.deletedAt = body["deleted_at"] as? String }
        if let value = body["encrypted_payload"] as? String { row.encryptedPayload = value }
        if let value = body["encryption_iv"] as? String { row.encryptionIv = value }
        if let value = body["encryption_version"] as? Int { row.encryptionVersion = value }
        if let value = body["content_hash"] as? String { row.contentHash = value }
        guard row.title.isEmpty, row.content.isEmpty else {
            return .pgError(400, code: "23514", message: "new row violates check constraint \"notes_launch_encrypted_only\"")
        }
        let now = stampLocked()
        row.updatedAt = now
        // The trigger moves display_updated_at to now when the update leaves it alone.
        if let value = body["display_updated_at"] as? String { row.displayUpdatedAt = value } else { row.displayUpdatedAt = now }
        notesById[id] = row
        return writeReply(request, row: row.json, created: false)
    }

    private func insertTag(_ request: WriteRequest, userId: String) -> Reply {
        guard let body = request.bodyObject, let id = body["id"] as? String, let name = body["name"] as? String else {
            return .pgError(400, code: "PGRST102", message: "bad body")
        }
        if tagsById[id] != nil {
            return .pgError(409, code: "23505", message: "duplicate key value violates unique constraint \"tags_pkey\"")
        }
        if tagsById.values.contains(where: { $0.userId == userId && $0.name == name }) {
            return .pgError(409, code: "23505", message: "duplicate key value violates unique constraint \"tags_user_id_name_key\"")
        }
        let now = stampLocked()
        let row = TagRow(userId: userId, id: id, name: name, color: body["color"] as? String ?? "stone", createdAt: now, updatedAt: now)
        tagsById[id] = row
        return writeReply(request, row: row.json, created: true)
    }

    private func updateTag(_ request: WriteRequest, userId: String) -> Reply {
        guard let body = request.bodyObject, let id = filter(request, "id") else { return .pgError(400, code: "PGRST102", message: "bad body") }
        guard var row = tagsById[id], row.userId == userId else { return writeReply(request, row: nil, created: false) }
        if let name = body["name"] as? String, tagsById.values.contains(where: { $0.userId == userId && $0.id != id && $0.name == name }) {
            return .pgError(409, code: "23505", message: "duplicate key value violates unique constraint \"tags_user_id_name_key\"")
        }
        if let name = body["name"] as? String { row.name = name }
        if let color = body["color"] as? String { row.color = color }
        row.updatedAt = stampLocked()
        tagsById[id] = row
        return writeReply(request, row: row.json, created: false)
    }

    private func insertLink(_ request: WriteRequest, userId: String) -> Reply {
        guard let body = request.bodyObject, let noteId = body["note_id"] as? String, let tagId = body["tag_id"] as? String else {
            return .pgError(400, code: "PGRST102", message: "bad body")
        }
        guard notesById[noteId]?.userId == userId, tagsById[tagId]?.userId == userId else {
            return .pgError(409, code: "23503", message: "insert or update on table \"note_tags\" violates foreign key constraint")
        }
        let link = Link(userId: userId, noteId: noteId, tagId: tagId)
        guard !links.contains(link) else {
            return .pgError(409, code: "23505", message: "duplicate key value violates unique constraint \"note_tags_pkey\"")
        }
        links.insert(link)
        return .response(status: 201, data: Data())
    }

    // MARK: Auth

    private func token(_ request: WriteRequest) -> Reply {
        let body = request.bodyObject
        switch request.value("grant_type") {
        case "password":
            guard let email = body?["email"] as? String, let account = accounts[email], account.password == body?["password"] as? String else {
                return .json(400, ["code": "invalid_credentials", "message": "Invalid login credentials"])
            }
            return issueSession(email: email, userId: account.userId)
        case "refresh_token":
            guard let token = body?["refresh_token"] as? String, let userId = refreshTokens.removeValue(forKey: token),
                  let email = accounts.first(where: { $0.value.userId == userId })?.key
            else {
                return .json(400, ["code": "refresh_token_not_found", "message": "Invalid Refresh Token: Refresh Token Not Found"])
            }
            return issueSession(email: email, userId: userId)
        default:
            return .json(400, ["code": "unsupported_grant_type", "message": "unsupported"])
        }
    }

    /// The lifetime of the next session issued, in seconds. Negative: already expired.
    var nextSessionLifetime: Int?

    private func issueSession(email: String, userId: String) -> Reply {
        let lifetime = nextSessionLifetime ?? 3600
        nextSessionLifetime = nil
        let access = Self.fakeJWT(sub: userId, lifetime: lifetime)
        let refresh = "refresh-\(UUID().uuidString.lowercased())"
        accessTokens[access] = userId
        refreshTokens[refresh] = userId
        let user: [String: Any] = [
            "id": userId, "aud": "authenticated", "role": "authenticated", "email": email,
            "created_at": "2026-01-01T00:00:00Z", "updated_at": "2026-01-01T00:00:00Z",
            "app_metadata": ["provider": "email"], "user_metadata": [String: Any](),
        ]
        return .json(200, [
            "access_token": access, "token_type": "bearer", "expires_in": lifetime,
            "expires_at": Int(Date().timeIntervalSince1970) + lifetime, "refresh_token": refresh, "user": user,
        ])
    }

    private static func fakeJWT(sub: String, lifetime: Int) -> String {
        func encode(_ object: [String: Any]) -> String {
            try! JSONSerialization.data(withJSONObject: object).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        let header = encode(["alg": "HS256", "typ": "JWT"])
        let payload = encode([
            "sub": sub, "exp": Int(Date().timeIntervalSince1970) + lifetime,
            "session_id": UUID().uuidString.lowercased(), "role": "authenticated",
        ])
        return "\(header).\(payload).fake-signature"
    }
}

/// One test's world: a store, a fake server, a signed-in client, and the transport.
final class WriteHarness: @unchecked Sendable {
    static let email = "test-account@example.invalid"
    static let otherEmail = "other-account@example.invalid"
    static let password = "fake-password-1"

    let fake = FakeWriteServer()
    let directory = StoreTestKit.temporaryDirectory()
    let store: LocalNoteDatabase
    let storage = MemoryAuthStorage()
    let gateway: SupabaseAuthGateway
    var urlSession: GatedSession { gateway.requests }
    var clock: Date

    init(at date: Date = StoreTestKit.now) throws {
        clock = date
        store = try StoreTestKit.open(directory)
        fake.add(email: Self.email, password: Self.password, userId: StoreTestKit.testUser)
        fake.add(email: Self.otherEmail, password: Self.password, userId: StoreTestKit.otherUser)
        gateway = SupabaseAuthGateway(configuration: fake.configuration, urlSession: fake.urlSession(), storage: storage)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    static func make() async throws -> WriteHarness {
        let harness = try WriteHarness()
        try await harness.signIn()
        return harness
    }

    func signIn(other: Bool = false) async throws {
        _ = try await gateway.signIn(email: other ? Self.otherEmail : Self.email, password: Self.password)
    }

    func server(user: LowercaseUUID = StoreTestKit.testUser, testAccount: TestAccountSetting = StoreTestKit.testAccount) throws -> SupabaseNoteWriteServer {
        try SupabaseNoteWriteServer(client: gateway.client, configuration: fake.configuration, urlSession: urlSession, userId: user, testAccount: testAccount)
    }

    func letters(user: LowercaseUUID = StoreTestKit.testUser, testAccount: TestAccountSetting = StoreTestKit.testAccount) throws -> SupabaseLetterServer {
        try SupabaseLetterServer(client: gateway.client, configuration: fake.configuration, urlSession: urlSession, userId: user, testAccount: testAccount)
    }

    func transport() throws -> ServerSyncTransport {
        let now = clock
        return try ServerSyncTransport(store: store, server: try server(), testAccount: StoreTestKit.testAccount, now: { now })
    }

    func drain(concurrency: Int = QueueBatches.concurrencyLimit) throws -> SyncDrain {
        let now = clock
        return SyncDrain(store: store, transport: try transport(), policy: .immediate, concurrencyLimit: concurrency, now: { now })
    }

    @discardableResult
    func runDrain(concurrency: Int = QueueBatches.concurrencyLimit) async throws -> DrainResult {
        try await drain(concurrency: concurrency).drain()
    }

    /// A new note through the save pipeline: its row and queued create.
    @discardableResult
    func createNote(title: String = "Fake title", html: String = "<p>Fake body</p>") throws -> String {
        try SyncKit.createNote(in: store, title: title, html: html, at: clock)
    }

    /// An edit through the save pipeline: the row and a queued update.
    func edit(_ noteId: String, title: String = "Fake title", html: String) throws {
        let note = StoreTestKit.existing(html, title: title, noteId: LowercaseUUID(noteId)!)
        try store.apply(StoreTestKit.write(title, html, for: note, key: StoreTestKit.key(), at: clock))
    }

    func local(_ noteId: String) throws -> StoredNoteRow {
        try #require(try store.note(id: LowercaseUUID(noteId)!))
    }

    /// SQL straight into the store, as an old or damaged file would hold it.
    /// A create whose insert lands on the server but whose reply is lost: the drain is
    /// stopped by a lock while the reply is held. The entry stays queued, unmarked.
    @MainActor func landWithReplyLost(_ matches: @escaping (WriteRequest) -> Bool) async throws {
        let held = fake.hold(when: matches)
        let holder = VaultKeyHolder()
        holder.hold(Kit.key(), for: Kit.testUser)
        let drain = try drain(concurrency: 1)
        let observation = drain.stopOnKeyClear(holder)
        let running = Task { try await drain.drain() }
        await held.untilArrived()
        holder.clear()
        _ = try await running.value
        held.open()
        observation.cancel()
    }

    func writeDirectly(_ block: (Database) throws -> Void) throws {
        try store.queue.write { try block($0) }
    }

    /// The current access token in the stored session.
    var accessToken: String? { gateway.client.auth.currentSession?.accessToken }
}
