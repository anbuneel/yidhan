import Foundation
import Supabase
import YidhanCore

/// `AccountExportReader` over the server (173-2): what the web's "Full backup" reads
/// that the phone does not hold. Only `GET` requests, and no others:
///
/// - The profile: the stored session's user, as the web reads `user` from its auth
///   context. `full_name` from `user_metadata` when it is a non-empty string, else null
///   (`user.user_metadata?.full_name || null`); `email`, else "". No request beyond a
///   token refresh when the stored one has expired.
/// - `GET /rest/v1/tags?select=id,name,color,user_id&user_id=eq.<id>&order=id.asc`:
///   every tag of the account. The web lists its whole tag list.
/// - `GET /rest/v1/note_shares?select=share_token,expires_at,created_at,note_id,user_id,
///   notes!inner(id)&user_id=eq.<id>&revoked_at=is.null&order=created_at.desc,id.asc`:
///   `fetchAllNoteShares` in `src/services/notes.ts`, which joins `notes!inner(title)`.
///   This joins the id only: the title column is empty on an encrypted row, and the
///   export names each link from the library anyway.
///
/// Both reads are paged by `limit` and `offset` until a short page. RLS returns only the
/// caller's rows; the query names the user too, and a row for anyone else fails the read.
/// No error carries the server's text or a token.
struct SupabaseAccountExportReader: AccountExportReader {
    let client: SupabaseClient
    let restURL: URL
    let anonKey: String
    let urlSession: GatedSession
    var pageSize = 1000

    func details(for userId: LowercaseUUID) async throws -> AccountExportDetails {
        let session = try await session(for: userId)
        let user = session.user
        let name: String? = if case .string(let value)? = user.userMetadata["full_name"], !value.isEmpty { value } else { nil }
        let profile = AccountProfile(displayName: name, email: user.email ?? "")

        let tagRows: [TagRow] = try await readAll("tags", session: session, query: [
            ("select", "id,name,color,user_id"),
            ("user_id", "eq.\(userId.value)"),
            ("order", "id.asc"),
        ])
        let shareRows: [ShareRow] = try await readAll("note_shares", session: session, query: [
            ("select", "share_token,expires_at,created_at,note_id,user_id,notes!inner(id)"),
            ("user_id", "eq.\(userId.value)"),
            ("revoked_at", "is.null"),
            ("order", "created_at.desc,id.asc"),
        ])
        // RLS scopes every read to the caller. A row for anyone else means the answer is
        // not this account's: nothing is exported.
        guard tagRows.allSatisfy({ LowercaseUUID($0.userId) == userId }),
              shareRows.allSatisfy({ LowercaseUUID($0.userId) == userId }) else {
            throw AccountExportFailure.server
        }
        return AccountExportDetails(
            profile: profile,
            tags: tagRows.map { LibraryTag(id: $0.id, name: $0.name, color: $0.color) },
            shareLinks: shareRows.map { AccountShareLink(noteId: $0.noteId, token: $0.token, expiresAt: $0.expiresAt, createdAt: $0.createdAt) }
        )
    }

    // MARK: Rows

    struct TagRow: Decodable {
        let id: String
        let name: String
        let color: String?
        let userId: String

        enum CodingKeys: String, CodingKey {
            case id, name, color
            case userId = "user_id"
        }
    }

    struct ShareRow: Decodable {
        let token: String
        let expiresAt: String?
        let createdAt: String
        let noteId: String
        let userId: String

        enum CodingKeys: String, CodingKey {
            case token = "share_token"
            case expiresAt = "expires_at"
            case createdAt = "created_at"
            case noteId = "note_id"
            case userId = "user_id"
        }
    }

    // MARK: Wire

    /// The stored session, refreshed if it expired, and only if it is `userId`'s.
    private func session(for userId: LowercaseUUID) async throws -> Session {
        let session: Session
        do {
            session = try await client.auth.session
        } catch {
            if Task.isCancelled { throw CancellationError() }
            switch SupabaseAuthGateway.classify(error) {
            case .network: throw AccountExportFailure.offline
            // No session: the reader is signing out, and the session says so.
            case .sessionRejected: throw AccountExportFailure.accountChanged
            case .server, .storedSignInUnreadable, .keyNotInTable: throw AccountExportFailure.server
            }
        }
        guard LowercaseUUID(session.user.id) == userId else { throw AccountExportFailure.accountChanged }
        return session
    }

    private func readAll<Row: Decodable>(_ table: String, session: Session, query: [(String, String)]) async throws -> [Row] {
        var rows: [Row] = []
        var offset = 0
        while true {
            try Task.checkCancellation()
            var components = URLComponents(url: restURL.appending(path: table), resolvingAgainstBaseURL: false)!
            components.queryItems = (query + [("limit", "\(pageSize)"), ("offset", "\(offset)")]).map { URLQueryItem(name: $0.0, value: $0.1) }
            var request = URLRequest(url: components.url!)
            request.httpMethod = "GET"
            request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            request.setValue(anonKey, forHTTPHeaderField: "apikey")
            request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("public", forHTTPHeaderField: "Accept-Profile")
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await urlSession.data(for: request)
            } catch {
                if Task.isCancelled { throw CancellationError() }
                throw SupabaseAuthGateway.isNetwork(error) ? AccountExportFailure.offline : AccountExportFailure.server
            }
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw AccountExportFailure.server
            }
            guard let page = try? JSONDecoder().decode([Row].self, from: data) else { throw AccountExportFailure.server }
            rows.append(contentsOf: page)
            if page.count < pageSize { return rows }
            offset += pageSize
        }
    }
}
