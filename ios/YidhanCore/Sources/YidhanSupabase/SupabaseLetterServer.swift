import Foundation
import Supabase
import YidhanCore

/// `LetterServer` over PostgREST (172-3): the web's `note_shares` requests, sent through
/// `SupabaseNoteWriteServer`'s request path, so the same session checks, refresh rule and
/// `EditingPermission` check run before every request.
///
/// The requests, as supabase-js sends them for `src/services/notes.ts`:
/// - read the row: `select('*').eq('note_id', id).maybeSingle()`. The web's
///   `getNoteShare` also filters `revoked_at is null`; this reads revoked rows too, so
///   the sheet can say a letter was stopped.
/// - insert: `insert({ note_id, share_token, encrypted_payload, iv, encryption_version,
///   expires_at }).select().single()`. No `user_id`: the column defaults to the
///   session's user.
/// - replace: `update({ share_token, encrypted_payload, iv, encryption_version,
///   expires_at, revoked_at: null }).eq('id', rowId).select().single()`, plus
///   `.eq('share_token', token)`, which the web does not send: the row is replaced only
///   while it holds the letter the sheet read. Zero rows (`PGRST116`) is `rowChanged`.
///   The web reads the row id first; the sheet already has it, from the row it read.
/// - revoke: `update({ revoked_at }).eq('note_id', id).is('revoked_at', null)`, plus
///   `.eq('share_token', token)`, which the web does not send: a letter another device
///   made since this one was read is not stopped by mistake.
/// - change the expiry: `update({ expires_at }).eq('note_id', id).is('revoked_at', null)
///   .select().single()`, plus `.eq('share_token', token)` and `.gt('expires_at', now)`,
///   which the web does not send. The update policy does not refuse an expired row, so
///   without the second filter a stale sheet could bring an expired letter back. Zero
///   rows (`PGRST116`) is `rowChanged`. The body names `expires_at` only, so the token,
///   the ciphertext and the link stay as they are.
///
/// No error carries the server's text, the token or the key: every failure is a
/// `LetterFailure` case with no payload.
public struct SupabaseLetterServer: LetterServer {
    public var userId: LowercaseUUID { base.userId }
    private let base: SupabaseNoteWriteServer

    /// Refused unless `EditingPermission` allows `userId`, as the note write server is.
    public init(
        client: SupabaseClient,
        configuration: SupabaseConfiguration,
        urlSession: URLSession,
        userId: LowercaseUUID,
        testAccount: TestAccountSetting
    ) throws {
        base = try SupabaseNoteWriteServer(client: client, configuration: configuration, urlSession: urlSession, userId: userId, testAccount: testAccount)
    }

    /// Over a server built without the permission check, so a test can show that each
    /// request checks again.
    init(unchecked base: SupabaseNoteWriteServer) {
        self.base = base
    }

    static let table = "note_shares"

    public func letter(noteId: LowercaseUUID) async throws -> LetterRow? {
        try await readOne(select: "*", noteId: noteId)
    }

    public func insertLetter(noteId: LowercaseUUID, _ write: LetterWrite) async throws -> LetterRow {
        var fields = Self.fields(write)
        fields["note_id"] = .string(noteId.value)
        return try await writeOne(method: "POST", query: [("select", "*")], body: WriteBody(fields))
    }

    public func replaceLetter(id: String, token: String, _ write: LetterWrite) async throws -> LetterRow {
        var fields = Self.fields(write)
        fields["revoked_at"] = .null
        return try await writeOne(method: "PATCH", query: [("id", "eq.\(id)"), ("share_token", "eq.\(token)"), ("select", "*")], body: WriteBody(fields))
    }

    public func revokeLetter(noteId: LowercaseUUID, token: String, at time: String) async throws {
        let query = [("note_id", "eq.\(noteId.value)"), ("revoked_at", "is.null"), ("share_token", "eq.\(token)")]
        let reply = try await send(SupabaseNoteWriteServer.Request(
            method: "PATCH",
            table: Self.table,
            query: query,
            headers: ["Content-Profile": "public", "Content-Type": "application/json"],
            body: WriteBody(["revoked_at": .string(time)]).jsonData()
        ))
        try Self.check(reply)
    }

    public func changeLetterExpiry(noteId: LowercaseUUID, token: String, _ change: LetterExpiryChange) async throws -> LetterRow {
        let query = [
            ("note_id", "eq.\(noteId.value)"), ("revoked_at", "is.null"), ("share_token", "eq.\(token)"),
            ("expires_at", "gt.\(change.liveAfter)"), ("select", "*"),
        ]
        return try await writeOne(method: "PATCH", query: query, body: WriteBody(["expires_at": .string(change.expiresAt)]))
    }

    // MARK: Request shapes

    /// The columns every share write sets (`encryptedFields` in `createNoteShare`).
    static func fields(_ write: LetterWrite) -> [String: WriteValue] {
        [
            "share_token": .string(write.token.value),
            "encrypted_payload": .string(write.encrypted.ciphertext),
            "iv": .string(write.encrypted.iv),
            "encryption_version": .integer(write.encrypted.version),
            "expires_at": .string(write.expiresAt),
        ]
    }

    private func readOne<Row: Decodable>(select: String, noteId: LowercaseUUID) async throws -> Row? {
        let reply = try await send(SupabaseNoteWriteServer.Request(
            method: "GET",
            table: Self.table,
            query: [("select", select), ("note_id", "eq.\(noteId.value)")],
            headers: ["Accept": "application/json", "Accept-Profile": "public"],
            body: nil
        ))
        try Self.check(reply)
        guard let rows = try? JSONDecoder().decode([Row].self, from: reply.data), rows.count <= 1 else {
            throw LetterFailure.unreadable
        }
        return rows.first
    }

    private func writeOne(method: String, query: [(String, String)], body: WriteBody) async throws -> LetterRow {
        let reply = try await send(SupabaseNoteWriteServer.Request(
            method: method,
            table: Self.table,
            query: query,
            headers: [
                "Accept": "application/vnd.pgrst.object+json",
                "Prefer": "return=representation",
                "Content-Type": "application/json",
                "Content-Profile": "public",
            ],
            body: body.jsonData()
        ))
        try Self.check(reply)
        guard let row = try? JSONDecoder().decode(LetterRow.self, from: reply.data) else { throw LetterFailure.unreadable }
        return row
    }

    /// One request through the note server's path, its failures made letter failures.
    private func send(_ request: SupabaseNoteWriteServer.Request) async throws -> SupabaseNoteWriteServer.Reply {
        do {
            return try await base.send(request)
        } catch let failure as SyncFailure {
            throw Self.letterFailure(failure)
        } catch {
            throw LetterFailure.server
        }
    }

    static func letterFailure(_ failure: SyncFailure) -> LetterFailure {
        // These three are marked as cancellations too, so they are checked first.
        if failure == .writesNotAllowed { return .notAllowed }
        if failure == .sessionEnded || failure == .accountChanged { return .sessionEnded }
        if failure.isCancellation { return .cancelled }
        if failure.urlError != nil { return .offline }
        return .server
    }

    private static func check(_ reply: SupabaseNoteWriteServer.Reply) throws {
        guard let error = reply.error else { return }
        switch error.code {
        case "23505": throw LetterFailure.alreadyExists
        case "23514": throw LetterFailure.expiryTooLong
        case "PGRST116": throw LetterFailure.rowChanged
        default: throw [408, 425, 429].contains(reply.status) || reply.status >= 500 ? LetterFailure.unclear : LetterFailure.server
        }
    }
}
