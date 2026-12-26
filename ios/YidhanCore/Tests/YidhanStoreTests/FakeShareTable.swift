import Foundation
@testable import YidhanCore

// The `note_shares` table of `FakeWriteServer` (172-3), with the server's rules from
// `launch_security_hardening.sql` and `default_user_id_to_auth_uid.sql`:
// - row-level security: a user reads and changes only their own rows, and inserts or
//   updates only rows whose note is theirs;
// - `user_id` defaults to the token's user; `unique(note_id)` and `unique(share_token)`
//   answer `23505`;
// - the encrypted-only check and the expiry trigger answer `23514`, the trigger against
//   the server's own clock, which a test can set apart from the phone's. The trigger
//   runs on every insert and on every update that sets `expires_at`
//   (`BEFORE INSERT OR UPDATE OF expires_at`).
//
// What the database does NOT refuse is not refused here either: the update policy lets
// an owner change an expired or revoked row. Only the request's own filters
// (`revoked_at=is.null`, `expires_at=gt.<time>`) keep those rows out.
//
// It runs under the fake server's lock. Every id, token and ciphertext here is fake or
// made by the code under test.

final class FakeShareTable: @unchecked Sendable {
    struct ShareRow: Equatable {
        var id: String
        var noteId: String
        var userId: String
        var token: String
        var payload: String
        var iv: String
        var version: Int
        var expiresAt: String
        var revokedAt: String?
        var createdAt: String

        var json: [String: Any] {
            [
                "id": id, "note_id": noteId, "user_id": userId, "share_token": token,
                "encrypted_payload": payload, "iv": iv, "encryption_version": version,
                "expires_at": expiresAt, "revoked_at": revokedAt.map { $0 as Any } ?? NSNull(),
                "created_at": createdAt,
            ]
        }
    }

    private let lock = NSLock()
    private var rowsById: [String: ShareRow] = [:]
    /// The server's clock. The phone's clock is the test's `now`.
    var serverNow: () -> Date = Date.init
    /// What an update stores for the `expires_at` it was sent, as a server that
    /// rewrites the timestamp would. Nil stores it as sent.
    var storesExpiry: ((String) -> String)?
    /// The next write this matches is applied, then answered with this instead.
    private var replyAfterApplying: (reply: FakeWriteServer.Reply, matches: (WriteRequest) -> Bool)?
    /// Every token any row has ever held, for the old-token checks.
    private(set) var tokensSeen: [String] = []

    var rows: [ShareRow] { lock.withLock { Array(rowsById.values) } }

    func row(noteId: String) -> ShareRow? { lock.withLock { rowsById.values.first { $0.noteId == noteId } } }

    func put(_ row: ShareRow) {
        lock.withLock {
            rowsById[row.id] = row
            tokensSeen.append(row.token)
        }
    }

    /// Another device's change to a row.
    func change(noteId: String, _ edit: (inout ShareRow) -> Void) {
        lock.withLock {
            guard let id = rowsById.values.first(where: { $0.noteId == noteId })?.id, var row = rowsById[id] else { return }
            edit(&row)
            rowsById[id] = row
            tokensSeen.append(row.token)
        }
    }

    func loseReplyAfterApplying(when matches: @escaping (WriteRequest) -> Bool) {
        answerAfterApplying(.failure(URLError(.networkConnectionLost)), when: matches)
    }

    /// A gateway's answer, say, to a write the database did.
    func answerAfterApplying(_ reply: FakeWriteServer.Reply, when matches: @escaping (WriteRequest) -> Bool) {
        lock.withLock { replyAfterApplying = (reply, matches) }
    }

    /// `fetch_shared_note`: the stored letter for a token, only while it is live and its
    /// note is not in the trash.
    func fetchShared(token: String, noteDeleted: (String) -> Bool) -> (payload: String, iv: String, version: Int)? {
        lock.withLock {
            guard let row = rowsById.values.first(where: { $0.token == token }), row.revokedAt == nil,
                  let ends = ServerTimestamp.milliseconds(row.expiresAt),
                  Double(ends) / 1000 > serverNow().timeIntervalSince1970,
                  !noteDeleted(row.noteId) else { return nil }
            return (row.payload, row.iv, row.version)
        }
    }

    // MARK: Handling

    typealias Reply = FakeWriteServer.Reply

    /// - Parameter noteOwner: the owner of a note row, nil when there is none.
    func handle(_ request: WriteRequest, userId: String, noteOwner: (String) -> String?) -> Reply {
        lock.withLock {
            let reply: Reply
            switch request.method {
            case "GET": reply = read(request, userId: userId)
            case "POST": reply = insert(request, userId: userId, noteOwner: noteOwner)
            case "PATCH": reply = update(request, userId: userId, noteOwner: noteOwner)
            default: reply = .pgError(405, code: "PGRST105", message: "method not allowed")
            }
            if request.method != "GET", let instead = replyAfterApplying, instead.matches(request) {
                replyAfterApplying = nil
                return instead.reply
            }
            return reply
        }
    }

    private func matching(_ request: WriteRequest, userId: String) -> [ShareRow]? {
        var rows = rowsById.values.filter { $0.userId == userId }
        for (column, value) in request.query where column != "select" {
            let field: (ShareRow) -> String? = {
                switch column {
                case "id": return { $0.id }
                case "note_id": return { $0.noteId }
                case "share_token": return { $0.token }
                case "revoked_at": return { $0.revokedAt }
                case "expires_at": return { $0.expiresAt }
                default: return { _ in "unknown" }
                }
            }()
            if value == "is.null" {
                rows = rows.filter { field($0) == nil }
            } else if value.hasPrefix("gt."), column == "expires_at" {
                // A timestamptz compared as a time, not as text.
                guard let bound = ServerTimestamp.milliseconds(String(value.dropFirst(3))) else { return nil }
                rows = rows.filter { (field($0).flatMap(ServerTimestamp.milliseconds) ?? .min) > bound }
            } else if value.hasPrefix("eq.") {
                let wanted = String(value.dropFirst(3))
                rows = rows.filter { field($0) == wanted }
            } else {
                return nil
            }
        }
        return rows.sorted { $0.id < $1.id }
    }

    private func project(_ row: ShareRow, _ select: String?) -> [String: Any] {
        guard let select, select != "*" else { return row.json }
        let columns = select.split(separator: ",").map(String.init)
        return row.json.filter { columns.contains($0.key) }
    }

    private func read(_ request: WriteRequest, userId: String) -> Reply {
        guard let rows = matching(request, userId: userId) else { return .pgError(400, code: "PGRST100", message: "unsupported filter") }
        return .json(200, rows.map { project($0, request.value("select")) })
    }

    /// The encrypted-only check, then the expiry trigger.
    private func checkRow(_ row: ShareRow) -> Reply? {
        guard !row.payload.isEmpty, !row.iv.isEmpty, row.version >= 1 else {
            return .pgError(400, code: "23514", message: "new row violates check constraint \"chk_note_shares_e2ee_only\"")
        }
        guard let ends = ServerTimestamp.milliseconds(row.expiresAt) else {
            return .pgError(400, code: "22007", message: "invalid input syntax for type timestamp with time zone")
        }
        if Double(ends) / 1000 > serverNow().timeIntervalSince1970 + 30 * 86_400 {
            return .pgError(400, code: "23514", message: "Share links cannot expire more than 30 days from now.")
        }
        return nil
    }

    private func insert(_ request: WriteRequest, userId: String, noteOwner: (String) -> String?) -> Reply {
        guard let body = request.bodyObject, let noteId = body["note_id"] as? String, let token = body["share_token"] as? String,
              let expires = body["expires_at"] as? String else {
            return .pgError(400, code: "23502", message: "null value violates not-null constraint")
        }
        // A client-sent user_id is honoured only if it is the caller, as the policy checks.
        if let sent = body["user_id"] as? String, sent != userId {
            return .pgError(403, code: "42501", message: "new row violates row-level security policy for table \"note_shares\"")
        }
        guard noteOwner(noteId) == userId else {
            return .pgError(403, code: "42501", message: "new row violates row-level security policy for table \"note_shares\"")
        }
        if rowsById.values.contains(where: { $0.noteId == noteId }) {
            return .pgError(409, code: "23505", message: "duplicate key value violates unique constraint \"note_shares_note_id_key\"")
        }
        if rowsById.values.contains(where: { $0.token == token }) {
            return .pgError(409, code: "23505", message: "duplicate key value violates unique constraint \"note_shares_share_token_key\"")
        }
        let row = ShareRow(
            id: UUID().uuidString.lowercased(), noteId: noteId, userId: userId, token: token,
            payload: body["encrypted_payload"] as? String ?? "", iv: body["iv"] as? String ?? "",
            version: body["encryption_version"] as? Int ?? 0, expiresAt: expires, revokedAt: nil,
            createdAt: VaultTime.isoString(serverNow())
        )
        if let refused = checkRow(row) { return refused }
        rowsById[row.id] = row
        tokensSeen.append(token)
        return writeReply(request, rows: [row], created: true)
    }

    private func update(_ request: WriteRequest, userId: String, noteOwner: (String) -> String?) -> Reply {
        guard let body = request.bodyObject else { return .pgError(400, code: "PGRST102", message: "bad body") }
        guard request.query.contains(where: { $0.0 != "select" }) else { return .pgError(400, code: "21000", message: "UPDATE requires a WHERE clause") }
        guard let rows = matching(request, userId: userId) else { return .pgError(400, code: "PGRST100", message: "unsupported filter") }
        var updated: [ShareRow] = []
        for var row in rows {
            if let value = body["share_token"] as? String {
                if rowsById.values.contains(where: { $0.token == value && $0.id != row.id }) {
                    return .pgError(409, code: "23505", message: "duplicate key value violates unique constraint \"note_shares_share_token_key\"")
                }
                row.token = value
            }
            if let value = body["encrypted_payload"] as? String { row.payload = value }
            if let value = body["iv"] as? String { row.iv = value }
            if let value = body["encryption_version"] as? Int { row.version = value }
            if let value = body["expires_at"] as? String { row.expiresAt = storesExpiry?(value) ?? value }
            if body.keys.contains("revoked_at") { row.revokedAt = body["revoked_at"] as? String }
            guard noteOwner(row.noteId) == userId else {
                return .pgError(403, code: "42501", message: "new row violates row-level security policy for table \"note_shares\"")
            }
            if body["expires_at"] != nil || body["encrypted_payload"] != nil, let refused = checkRow(row) { return refused }
            updated.append(row)
        }
        for row in updated {
            rowsById[row.id] = row
            tokensSeen.append(row.token)
        }
        return writeReply(request, rows: updated, created: false)
    }

    private func writeReply(_ request: WriteRequest, rows: [ShareRow], created: Bool) -> Reply {
        guard request.value("select") != nil else { return .response(status: created ? 201 : 204, data: Data()) }
        let projected = rows.map { project($0, request.value("select")) }
        if request.header("Accept") == "application/vnd.pgrst.object+json" {
            guard projected.count == 1 else { return .zeroRows }
            return .json(created ? 201 : 200, projected[0])
        }
        return .json(created ? 201 : 200, projected)
    }
}
