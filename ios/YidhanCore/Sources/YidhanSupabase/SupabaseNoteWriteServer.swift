import Foundation
import Supabase
import YidhanCore

/// `NoteWriteServer` over PostgREST (milestone 168, session 2): the web's note, tag and
/// note-tag writes, request for request.
///
/// Request shapes follow supabase-js, which the web uses:
/// - Query strings are encoded as `URLSearchParams` encodes them. A timestamp filter's
///   `+` goes out as `%2B`, so PostgREST does not read it as a space.
/// - `.select()` after a write sends `Prefer: return=representation` and `select=`.
/// - `.maybeSingle()` on a write sends `Accept: application/vnd.pgrst.object+json` and
///   reads PostgREST's zero-row `PGRST116` as no row. On a read it sends
///   `Accept: application/json`, reads an array, and takes more than one row as an error.
/// - Writes carry `Content-Profile: public`, reads `Accept-Profile: public`.
///
/// Every request takes its token from the stored session and checks that the session is
/// this server's user. Another user's session is refused before anything is sent, so
/// nothing of one account goes out under another's token.
///
/// The refresh rule is `SupabaseNotePuller`'s (166-1): a refused request gets one
/// refresh and one retry, only while the stored session still holds the token that
/// failed. A 401 is refused. A 403 is refused unless it carries Postgres code `42501`,
/// which is row-level security or a missing grant: that is the server's answer about
/// the row, not about the session, and it is returned as it is.
///
/// `EditingPermission` is checked when this is built and before every request.
public struct SupabaseNoteWriteServer: NoteWriteServer {
    public let userId: LowercaseUUID
    private let client: SupabaseClient
    private let restURL: URL
    private let anonKey: String
    private let urlSession: URLSession
    private let testAccount: TestAccountSetting

    public enum BuildError: Error, Equatable {
        /// `EditingPermission` does not allow this user to write.
        case editingNotAllowed
    }

    /// Refused unless `EditingPermission` allows `userId`. With no test account
    /// configured, nothing is built.
    public init(
        client: SupabaseClient,
        configuration: SupabaseConfiguration,
        urlSession: URLSession,
        userId: LowercaseUUID,
        testAccount: TestAccountSetting
    ) throws {
        guard EditingPermission.allowsEditing(userId: userId, testAccount: testAccount) else {
            throw BuildError.editingNotAllowed
        }
        self.init(unchecked: client, configuration: configuration, urlSession: urlSession, userId: userId, testAccount: testAccount)
    }

    /// Builds without the permission check, so a test can show that each request checks
    /// again.
    init(unchecked client: SupabaseClient, configuration: SupabaseConfiguration, urlSession: URLSession, userId: LowercaseUUID, testAccount: TestAccountSetting) {
        self.client = client
        restURL = configuration.url.appending(path: "rest/v1")
        anonKey = configuration.anonKey
        self.urlSession = urlSession
        self.userId = userId
        self.testAccount = testAccount
    }

    // MARK: Notes

    public func noteStamp(id: String) async throws -> ServerNoteStamp? {
        try await readOne(table: "notes", select: "id, updated_at, content_hash", filters: [("id", id)])
    }

    public func noteUpdatedAt(id: String) async throws -> String? {
        let row: UpdatedAtRow? = try await readOne(table: "notes", select: "updated_at", filters: [("id", id)])
        return row?.updatedAt
    }

    public func note(id: String) async throws -> ServerNoteRow? {
        try await readOne(table: "notes", select: "*", filters: [("id", id)])
    }

    public func insertNote(_ body: WriteBody) async throws -> ServerNoteRow? {
        try await writeOne(method: "POST", table: "notes", filters: [], select: "*", body: body)
    }

    public func insertRebuiltNote(_ body: WriteBody) async throws -> String? {
        let row: UpdatedAtRow? = try await writeOne(method: "POST", table: "notes", filters: [], select: "updated_at", body: body)
        return row?.updatedAt
    }

    public func updateNote(id: String, _ body: WriteBody, matchingUpdatedAt: String?) async throws -> ServerNoteRow? {
        var filters = [("id", id)]
        if let matchingUpdatedAt { filters.append(("updated_at", matchingUpdatedAt)) }
        return try await writeOne(method: "PATCH", table: "notes", filters: filters, select: "*", body: body)
    }

    public func patchNote(id: String, _ body: WriteBody, select columns: String) async throws -> String? {
        let row: UpdatedAtRow? = try await writeOne(method: "PATCH", table: "notes", filters: [("id", id)], select: columns, body: body)
        return row?.updatedAt
    }

    public func deleteNote(id: String) async throws {
        try await writeNone(method: "DELETE", table: "notes", filters: [("id", id)], body: nil)
    }

    // MARK: Tags

    public func tagStamp(id: String) async throws -> ServerTagVersion? {
        try await readOne(table: "tags", select: "id, created_at, updated_at", filters: [("id", id)])
    }

    public func tag(named name: String) async throws -> ServerTagVersion? {
        try await readOne(table: "tags", select: "*", filters: [("name", name)])
    }

    public func insertTag(_ body: WriteBody) async throws -> ServerTagVersion? {
        try await writeOne(method: "POST", table: "tags", filters: [], select: "*", body: body)
    }

    public func updateTag(id: String, _ body: WriteBody) async throws -> ServerTagVersion? {
        try await writeOne(method: "PATCH", table: "tags", filters: [("id", id)], select: "*", body: body)
    }

    public func deleteTag(id: String) async throws {
        try await writeNone(method: "DELETE", table: "tags", filters: [("id", id)], body: nil)
    }

    // MARK: Note-tag links

    public func insertNoteTag(noteId: String, tagId: String) async throws {
        try await writeNone(method: "POST", table: "note_tags", filters: [], body: WriteBody(["note_id": .string(noteId), "tag_id": .string(tagId)]))
    }

    public func deleteNoteTag(noteId: String, tagId: String) async throws {
        try await writeNone(method: "DELETE", table: "note_tags", filters: [("note_id", noteId), ("tag_id", tagId)], body: nil)
    }

    // MARK: Request shapes

    private struct UpdatedAtRow: Decodable {
        let updatedAt: String
        enum CodingKeys: String, CodingKey { case updatedAt = "updated_at" }
    }

    /// `select(columns).eq(...).maybeSingle()`: an array of at most one row.
    private func readOne<Row: Decodable>(table: String, select: String, filters: [(String, String)]) async throws -> Row? {
        let query = [("select", Self.cleanColumns(select))] + filters.map { ($0.0, "eq.\($0.1)") }
        let reply = try await send(Request(method: "GET", table: table, query: query, headers: [
            "Accept": "application/json",
            "Accept-Profile": "public",
        ], body: nil))
        try reply.throwIfFailed()
        guard let rows = try? JSONDecoder().decode([Row].self, from: reply.data) else {
            throw SyncFailure.refused("Unreadable reply from \(table)")
        }
        guard rows.count <= 1 else {
            throw SyncFailure.server(status: 406, code: "PGRST116", message: "JSON object requested, multiple (or no) rows returned")
        }
        return rows.first
    }

    /// `insert(body)` or `update(body).eq(...)`, then `.select(columns).maybeSingle()`.
    private func writeOne<Row: Decodable>(method: String, table: String, filters: [(String, String)], select: String, body: WriteBody) async throws -> Row? {
        let query = filters.map { ($0.0, "eq.\($0.1)") } + [("select", Self.cleanColumns(select))]
        let reply = try await send(Request(method: method, table: table, query: query, headers: [
            "Accept": "application/vnd.pgrst.object+json",
            "Prefer": "return=representation",
            "Content-Type": "application/json",
            "Content-Profile": "public",
        ], body: body.jsonData()))
        if reply.isZeroRowsForSingle { return nil }
        try reply.throwIfFailed()
        guard let row = try? JSONDecoder().decode(Row.self, from: reply.data) else {
            throw SyncFailure.refused("Unreadable reply from \(table)")
        }
        return row
    }

    /// A write with no row returned: `insert(body)` or `delete().eq(...)`.
    private func writeNone(method: String, table: String, filters: [(String, String)], body: WriteBody?) async throws {
        let query = filters.map { ($0.0, "eq.\($0.1)") }
        var headers = ["Content-Profile": "public"]
        if body != nil { headers["Content-Type"] = "application/json" }
        let reply = try await send(Request(method: method, table: table, query: query, headers: headers, body: body?.jsonData()))
        try reply.throwIfFailed()
    }

    /// `select()` drops white space outside quotes.
    static func cleanColumns(_ columns: String) -> String {
        var quoted = false
        var out = ""
        for character in columns {
            if character.isWhitespace && !quoted { continue }
            if character == "\"" { quoted.toggle() }
            out.append(character)
        }
        return out
    }

    /// `URLSearchParams` encoding: letters, digits and `*-._` stay; a space is `+`;
    /// everything else is percent-encoded from UTF-8.
    static func formEncode(_ text: String) -> String {
        var out = ""
        for byte in text.utf8 {
            switch byte {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x2A, 0x2D, 0x2E, 0x5F:
                out.append(Character(UnicodeScalar(byte)))
            case 0x20:
                out.append("+")
            default:
                out.append(String(format: "%%%02X", byte))
            }
        }
        return out
    }

    // MARK: Sending

    struct Request {
        let method: String
        let table: String
        let query: [(String, String)]
        let headers: [String: String]
        let body: Data?
    }

    struct Reply {
        let status: Int
        let data: Data

        var error: (code: String?, message: String, details: String?)? {
            guard !(200..<300).contains(status) else { return nil }
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            return (object?["code"] as? String, object?["message"] as? String ?? "HTTP \(status)", object?["details"] as? String)
        }

        /// PostgREST's answer to `vnd.pgrst.object+json` when no row matched.
        var isZeroRowsForSingle: Bool {
            guard let error, error.code == "PGRST116", let details = error.details else { return false }
            return details.contains("0 rows")
        }

        func throwIfFailed() throws {
            guard let error else { return }
            throw SyncFailure.server(status: status, code: error.code, message: error.message)
        }

        /// The session was refused. Row-level security (`42501`) is the row's answer, not
        /// the session's.
        var isRefused: Bool {
            if status == 401 { return true }
            if status == 403 { return error?.code != "42501" }
            return false
        }
    }

    private struct Token {
        var access: String
        var refresh: String
    }

    /// One request with the refresh rule.
    func send(_ request: Request) async throws -> Reply {
        var token = try await sessionToken()
        let first = try await perform(request, accessToken: token.access)
        guard first.isRefused else { return first }

        // Read the stored session with no request. Another account: refuse. The same
        // account with a new token: another send in this batch refreshed already, so
        // retry once with that token and do not refresh again.
        guard let stored = client.auth.currentSession else { throw SyncFailure.sessionEnded }
        guard LowercaseUUID(stored.user.id) == userId else { throw SyncFailure.accountChanged }
        if stored.accessToken != token.access {
            return try await retryOnce(request, with: Token(access: stored.accessToken, refresh: stored.refreshToken))
        }
        let refreshed: Session
        do {
            refreshed = try await client.auth.refreshSession(refreshToken: token.refresh)
        } catch {
            throw Self.sessionFailure(error)
        }
        guard LowercaseUUID(refreshed.user.id) == userId else { throw SyncFailure.accountChanged }
        return try await retryOnce(request, with: Token(access: refreshed.accessToken, refresh: refreshed.refreshToken))
    }

    /// The one retry after a refusal. A second refusal ends the session, signed out
    /// locally if the stored session still holds the refused token.
    private func retryOnce(_ request: Request, with token: Token) async throws -> Reply {
        let second = try await perform(request, accessToken: token.access)
        guard second.isRefused else { return second }
        if client.auth.currentSession?.accessToken == token.access {
            try? await client.auth.signOut(scope: .local)
        }
        throw SyncFailure.sessionEnded
    }

    private func sessionToken() async throws -> Token {
        guard EditingPermission.allowsEditing(userId: userId, testAccount: testAccount) else { throw SyncFailure.writesNotAllowed }
        // Nothing is read from the session store when no session is stored: a signed-out
        // device sends nothing.
        guard let stored = client.auth.currentSession else { throw SyncFailure.sessionEnded }
        // The stored session's user is checked before `client.auth.session`, which may
        // refresh: another account's session is never refreshed or sent.
        guard LowercaseUUID(stored.user.id) == userId else { throw SyncFailure.accountChanged }
        let session: Session
        do {
            // Refreshes when the access token has expired.
            session = try await client.auth.session
        } catch {
            throw Self.sessionFailure(error)
        }
        guard LowercaseUUID(session.user.id) == userId else { throw SyncFailure.accountChanged }
        return Token(access: session.accessToken, refresh: session.refreshToken)
    }

    private func perform(_ request: Request, accessToken: String) async throws -> Reply {
        guard EditingPermission.allowsEditing(userId: userId, testAccount: testAccount) else { throw SyncFailure.writesNotAllowed }
        try Task.checkCancellation()
        var url = restURL.appending(path: request.table)
        if !request.query.isEmpty {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            components.percentEncodedQuery = request.query.map { "\(Self.formEncode($0.0))=\(Self.formEncode($0.1))" }.joined(separator: "&")
            url = components.url!
        }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = request.method
        urlRequest.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        urlRequest.setValue(anonKey, forHTTPHeaderField: "apikey")
        urlRequest.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }
        urlRequest.httpBody = request.body
        do {
            let (data, response) = try await urlSession.data(for: urlRequest)
            guard let http = response as? HTTPURLResponse else { throw SyncFailure.refused("No HTTP response") }
            return Reply(status: http.statusCode, data: data)
        } catch let failure as SyncFailure {
            throw failure
        } catch is CancellationError {
            throw SyncFailure.cancelled
        } catch let error as URLError {
            throw SyncFailure.transport(error)
        } catch {
            if SupabaseAuthGateway.isNetwork(error) {
                throw SyncFailure(urlError: URLError.Code(rawValue: (error as NSError).code), message: "Network error")
            }
            throw SyncFailure.refused("Request failed")
        }
    }

    /// Getting or refreshing the session failed. Offline retries; a refused session
    /// sends nothing more and records nothing.
    private static func sessionFailure(_ error: any Error) -> SyncFailure {
        if let urlError = error as? URLError { return .transport(urlError) }
        if error is CancellationError { return .cancelled }
        switch SupabaseAuthGateway.classify(error) {
        case .network: return SyncFailure(urlError: .notConnectedToInternet, message: "Network error")
        case .sessionRejected: return .sessionEnded
        default: return .retryable("Could not refresh the session")
        }
    }
}
