import Foundation
import Supabase
import YidhanCore

/// `NotePuller` over supabase-swift's PostgREST client: the same three reads as the web,
/// paged until a short page, with nothing cached on disk.
///
/// Each request carries the access token this pull took from the stored session, so the
/// refresh rule below knows which token failed. The rule is `SupabaseMetadataReader`'s:
/// a 401 or 403 gets one refresh and one retry, but only while the stored session still
/// holds the token that failed. Otherwise the pull throws `accountChanged` and touches
/// nothing, so a late answer for a signed-out user cannot remove the next user's session.
/// A retry refused with a token minted a moment ago clears the session, if it is still
/// that session, and throws `sessionRejected`.
///
/// Nothing here writes. Every request is a `GET`.
struct SupabaseNotePuller: NotePuller {
    let client: SupabaseClient
    let restURL: URL
    let anonKey: String
    let urlSession: GatedSession
    var pageSize = SupabaseNotePuller.defaultPageSize

    /// The web's `PAGE_SIZE` (`src/lib/supabase.ts`), and PostgREST's usual row cap.
    static let defaultPageSize = 1000

    func pull(for userId: LowercaseUUID) async throws -> PulledRows {
        var token = try await sessionToken(for: userId)
        // The order of reads matches the web: notes, then tags, then note-tag links.
        let notes: [ServerNoteRow] = try await readAll(token: &token, userId: userId) { rest, from, to in
            rest.from("notes").select("*").order("id").range(from: from, to: to)
        }
        let tags: [ServerTagRow] = try await readAll(token: &token, userId: userId) { rest, from, to in
            rest.from("tags").select("*").order("id").range(from: from, to: to)
        }
        let noteTags: [ServerNoteTagRow] = try await readAll(token: &token, userId: userId) { rest, from, to in
            rest.from("note_tags").select("note_id, tag_id").order("note_id").order("tag_id").range(from: from, to: to)
        }
        return PulledRows(notes: notes, tags: tags, noteTags: noteTags)
    }

    // MARK: Pages

    private struct Token {
        var access: String
        var refresh: String
    }

    /// Reads every page of one query. Any failed page fails the whole read.
    private func readAll<Row: Decodable>(
        token: inout Token,
        userId: LowercaseUUID,
        query: (PostgrestClient, Int, Int) -> PostgrestTransformBuilder
    ) async throws -> [Row] {
        var rows: [Row] = []
        var offset = 0
        while true {
            let data = try await readPage(token: &token, userId: userId) { rest in
                query(rest, offset, offset + pageSize - 1)
            }
            guard let page = try? JSONDecoder().decode([Row].self, from: data) else {
                throw AuthGatewayError.server(message: "")
            }
            rows.append(contentsOf: page)
            if page.count < pageSize { return rows }
            offset += pageSize
        }
    }

    /// One page, with the refresh rule.
    private func readPage(token: inout Token, userId: LowercaseUUID, query: (PostgrestClient) -> PostgrestTransformBuilder) async throws -> Data {
        let first = try await send(accessToken: token.access, query)
        guard first.isRefused else { return try first.body() }

        guard client.auth.currentSession?.accessToken == token.access else {
            throw VaultProcedureError.accountChanged
        }
        let refreshed: Session
        do {
            refreshed = try await client.auth.refreshSession(refreshToken: token.refresh)
        } catch {
            throw SupabaseAuthGateway.classify(error)
        }
        guard LowercaseUUID(refreshed.user.id) == userId else { throw VaultProcedureError.accountChanged }
        token = Token(access: refreshed.accessToken, refresh: refreshed.refreshToken)

        let second = try await send(accessToken: token.access, query)
        guard second.isRefused else { return try second.body() }
        if client.auth.currentSession?.accessToken == token.access {
            try? await client.auth.signOut(scope: .local)
        }
        throw AuthGatewayError.sessionRejected
    }

    // MARK: Requests

    private func sessionToken(for userId: LowercaseUUID) async throws -> Token {
        let session: Session
        do {
            // Refreshes when the access token has expired.
            session = try await client.auth.session
        } catch {
            throw SupabaseAuthGateway.classify(error)
        }
        guard LowercaseUUID(session.user.id) == userId else { throw VaultProcedureError.accountChanged }
        return Token(access: session.accessToken, refresh: session.refreshToken)
    }

    /// A PostgREST client that sends this token and nothing else. Its fetch records the
    /// status in `status`, so a refusal can be told from other errors whatever error
    /// type supabase-swift throws for it. Retries are off: a failed page fails the pull,
    /// and the reader pulls again.
    private func rest(accessToken: String, status: StatusBox) -> PostgrestClient {
        let urlSession = urlSession
        return PostgrestClient(
            url: restURL,
            headers: [
                "apikey": anonKey,
                "Authorization": "Bearer \(accessToken)",
            ],
            fetch: { request in
                var request = request
                request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
                let (data, response) = try await urlSession.data(for: request)
                status.set((response as? HTTPURLResponse)?.statusCode)
                return (data, response)
            },
            retryEnabled: false
        )
    }

    private final class StatusBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Int?
        func set(_ status: Int?) { lock.withLock { value = status } }
        var status: Int? { lock.withLock { value } }
    }

    private struct PageReply {
        let status: Int?
        let data: Data?

        var isRefused: Bool { status == 401 || status == 403 }

        func body() throws -> Data {
            guard let status, (200..<300).contains(status), let data else { throw AuthGatewayError.server(message: "") }
            return data
        }
    }

    private func send(accessToken: String, _ query: (PostgrestClient) -> PostgrestTransformBuilder) async throws -> PageReply {
        let box = StatusBox()
        do {
            let response = try await query(rest(accessToken: accessToken, status: box)).execute()
            return PageReply(status: response.status, data: response.data)
        } catch {
            // An answer arrived and was an error status: PostgREST's error body or a bare
            // HTTP error. No answer at all: offline or something else.
            if let status = box.status { return PageReply(status: status, data: nil) }
            if SupabaseAuthGateway.isNetwork(error) { throw AuthGatewayError.network }
            throw AuthGatewayError.server(message: "")
        }
    }
}
