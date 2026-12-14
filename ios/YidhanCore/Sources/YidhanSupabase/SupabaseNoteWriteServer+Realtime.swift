import Foundation
import YidhanCore

/// The per-note link read a realtime `note_tags` event leads to (milestone 168, session
/// 4): the web's `reconcileNoteTags(userId, noteId)`. It goes through the same `send` as
/// the writes and the pull, with the same session and permission rules. A GET.
extension SupabaseNoteWriteServer: NoteLinkReader {
    public func noteTagsPage(forNote noteId: String, afterTagId: String?, limit: Int) async throws -> [ServerNoteTagRow] {
        var query: [(String, String)] = [("select", Self.cleanColumns("note_id, tag_id")), ("note_id", "eq.\(noteId)")]
        if let afterTagId { query.append(("tag_id", "gt.\(afterTagId)")) }
        query += [("order", "tag_id.asc"), ("limit", String(limit))]
        let reply = try await send(Request(method: "GET", table: "note_tags", query: query, headers: [
            "Accept": "application/json",
            "Accept-Profile": "public",
        ], body: nil))
        try reply.throwIfFailed()
        guard let rows = try? JSONDecoder().decode([ServerNoteTagRow].self, from: reply.data) else {
            throw SyncFailure.refused("Unreadable page from note_tags")
        }
        return rows
    }
}
