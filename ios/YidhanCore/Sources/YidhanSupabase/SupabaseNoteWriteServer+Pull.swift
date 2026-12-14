import Foundation
import YidhanCore

/// The pull's reads over PostgREST (milestone 168, session 3). They go through the same
/// `send` as the writes, so they share its rules: `EditingPermission` before every
/// request, the stored session's user checked before anything is sent, and the 166-1
/// refresh rule. Every request is a GET.
///
/// Request shapes follow supabase-js: `select`, then the filters, then `order`, then
/// `limit`, in that order in the query string. Pages are keyset pages (`id=gt.<last>`),
/// where the web uses `.range()` offsets; see `NotePullServer`.
extension SupabaseNoteWriteServer: NotePullServer {
    public func notesPage(updatedAfter: String?, after: PullPageKey?, limit: Int) async throws -> [ServerNoteRow] {
        try await readPage(table: "notes", select: "*", filters: Self.timeFilters(updatedAfter, after), order: "updated_at.asc,id.asc", limit: limit)
    }

    public func noteIdsPage(afterId: String?, limit: Int) async throws -> [String] {
        let rows: [ServerIdRow] = try await readPage(table: "notes", select: "id", filters: Self.filters(nil, afterId), order: "id.asc", limit: limit)
        return rows.map(\.id)
    }

    public func tagsPage(updatedAfter: String?, after: PullPageKey?, limit: Int) async throws -> [ServerTagVersion] {
        try await readPage(table: "tags", select: "*", filters: Self.timeFilters(updatedAfter, after), order: "updated_at.asc,id.asc", limit: limit)
    }

    public func tagsPageById(afterId: String?, limit: Int) async throws -> [ServerTagVersion] {
        try await readPage(table: "tags", select: "*", filters: Self.filters(nil, afterId), order: "id.asc", limit: limit)
    }

    public func tagIdsPage(afterId: String?, limit: Int) async throws -> [String] {
        let rows: [ServerIdRow] = try await readPage(table: "tags", select: "id", filters: Self.filters(nil, afterId), order: "id.asc", limit: limit)
        return rows.map(\.id)
    }

    public func noteTagsPage(after: ServerNoteTagRow?, limit: Int) async throws -> [ServerNoteTagRow] {
        var filters: [(String, String)] = []
        if let after {
            filters.append(("or", "(note_id.gt.\(after.noteId),and(note_id.eq.\(after.noteId),tag_id.gt.\(after.tagId)))"))
        }
        return try await readPage(table: "note_tags", select: "note_id, tag_id", filters: filters, order: "note_id.asc,tag_id.asc", limit: limit)
    }

    /// The cursor filter, then the `(updated_at, id)` key. The timestamp is the server's
    /// raw text, double-quoted inside the logic tree so its `:`, `.` and `+` are read as
    /// part of the value.
    private static func timeFilters(_ updatedAfter: String?, _ after: PullPageKey?) -> [(String, String)] {
        var filters: [(String, String)] = []
        if let updatedAfter { filters.append(("updated_at", "gt.\(updatedAfter)")) }
        if let after {
            filters.append(("or", "(updated_at.gt.\"\(after.updatedAt)\",and(updated_at.eq.\"\(after.updatedAt)\",id.gt.\(after.id)))"))
        }
        return filters
    }

    private static func filters(_ updatedAfter: String?, _ afterId: String?) -> [(String, String)] {
        var filters: [(String, String)] = []
        if let updatedAfter { filters.append(("updated_at", "gt.\(updatedAfter)")) }
        if let afterId { filters.append(("id", "gt.\(afterId)")) }
        return filters
    }

    /// One page of a list read. A reply that does not decode is a failed page.
    private func readPage<Row: Decodable>(
        table: String,
        select: String,
        filters: [(String, String)],
        order: String,
        limit: Int
    ) async throws -> [Row] {
        let query = [("select", Self.cleanColumns(select))] + filters + [("order", order), ("limit", String(limit))]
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
