import Foundation
import YidhanCore

/// The pull's reads over PostgREST (milestone 168, session 3). They go through the same
/// `send` as the writes, so they share its rules: `EditingPermission` before every
/// request, the stored session's user checked before anything is sent, and the 166-1
/// refresh rule. Every request is a GET.
///
/// Request shapes follow supabase-js: `select`, then the filter, then `order`, then
/// `offset` and `limit` from `.range(from, to)`, in that order in the query string.
extension SupabaseNoteWriteServer: NotePullServer {
    public func notesPage(updatedAfter: String?, offset: Int, limit: Int) async throws -> [ServerNoteRow] {
        try await readPage(table: "notes", select: "*", updatedAfter: updatedAfter, order: "id.asc", offset: offset, limit: limit)
    }

    public func noteIdsPage(offset: Int, limit: Int) async throws -> [String] {
        let rows: [ServerIdRow] = try await readPage(table: "notes", select: "id", updatedAfter: nil, order: "id.asc", offset: offset, limit: limit)
        return rows.map(\.id)
    }

    public func tagsPage(updatedAfter: String?, offset: Int, limit: Int) async throws -> [ServerTagVersion] {
        try await readPage(table: "tags", select: "*", updatedAfter: updatedAfter, order: "id.asc", offset: offset, limit: limit)
    }

    public func tagIdsPage(offset: Int, limit: Int) async throws -> [String] {
        let rows: [ServerIdRow] = try await readPage(table: "tags", select: "id", updatedAfter: nil, order: "id.asc", offset: offset, limit: limit)
        return rows.map(\.id)
    }

    public func noteTagsPage(offset: Int, limit: Int) async throws -> [ServerNoteTagRow] {
        try await readPage(table: "note_tags", select: "note_id, tag_id", updatedAfter: nil, order: "note_id.asc,tag_id.asc", offset: offset, limit: limit)
    }

    /// One page of a list read. A reply that does not decode is a failed page.
    private func readPage<Row: Decodable>(
        table: String,
        select: String,
        updatedAfter: String?,
        order: String,
        offset: Int,
        limit: Int
    ) async throws -> [Row] {
        var query = [("select", Self.cleanColumns(select))]
        if let updatedAfter { query.append(("updated_at", "gt.\(updatedAfter)")) }
        query += [("order", order), ("offset", String(offset)), ("limit", String(limit))]
        let reply = try await send(Request(method: "GET", table: table, query: query, headers: [
            "Accept": "application/json",
            "Accept-Profile": "public",
        ], body: nil))
        try reply.throwIfFailed()
        guard let rows = try? JSONDecoder().decode([Row].self, from: reply.data) else {
            throw SyncFailure.refused("Unreadable page from \(table)")
        }
        return rows
    }
}
