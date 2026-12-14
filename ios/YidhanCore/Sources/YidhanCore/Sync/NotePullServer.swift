import Foundation

// The server side of a sync pull (milestone 168, session 3).
//
// `NotePullServer` is the list of reads the web's `doPullRemoteChanges`
// (`src/services/syncEngine.ts`) and `reconcileNoteTags` (`src/services/noteTagSync.ts`)
// make, one page at a time. Each is a GET. The paging loop and every rule about what to
// do with the rows live in `SyncPuller` (YidhanStore). The only real server is
// `SupabaseNoteWriteServer` (YidhanSupabase); tests use a fake PostgREST. The web pages
// with `range` (offsets); iOS pages by key, for the reason below.
//
// Nothing here holds or needs a key. Rows are ciphertext and are stored as they come.

/// The reads one pull makes. Every method throws `SyncFailure`, mapped from the HTTP
/// status and the Postgres or PostgREST code only. A refusal that is not the server's
/// answer (another account signed in, the session ended, editing not allowed) has
/// `isCancellation` set, and nothing was sent.
///
/// Each method reads one page of at most `limit` rows, after a key: the last row of the
/// page before, or nil for the first page. Keyset pages, not offsets: a row deleted on
/// another device between two pages cannot shift a surviving row out of the read, so a
/// read that finishes really is every row (Codex finding on #348).
public protocol NotePullServer: Sendable {
    /// The user every request is sent as.
    var userId: LowercaseUUID { get }

    /// `from('notes').select('*')[.gt('updated_at', after)][.gt('id', afterId)].order('id').limit(n)`
    func notesPage(updatedAfter: String?, afterId: String?, limit: Int) async throws -> [ServerNoteRow]
    /// `from('notes').select('id')[.gt('id', afterId)].order('id').limit(n)`, the note
    /// membership scan.
    func noteIdsPage(afterId: String?, limit: Int) async throws -> [String]
    /// `from('tags').select('*')[.gt('updated_at', after)][.gt('id', afterId)].order('id').limit(n)`
    func tagsPage(updatedAfter: String?, afterId: String?, limit: Int) async throws -> [ServerTagVersion]
    /// `from('tags').select('id')[.gt('id', afterId)].order('id').limit(n)`, the tag
    /// membership scan.
    func tagIdsPage(afterId: String?, limit: Int) async throws -> [String]
    /// `from('note_tags').select('note_id, tag_id')[.or(after)].order('note_id').order('tag_id').limit(n)`,
    /// the link scan `reconcileNoteTags` makes. `after` is the last link of the page
    /// before: `or=(note_id.gt.A,and(note_id.eq.A,tag_id.gt.B))`.
    func noteTagsPage(after: ServerNoteTagRow?, limit: Int) async throws -> [ServerNoteTagRow]
}

/// One `id` column row, as a membership scan reads it.
public struct ServerIdRow: Decodable, Equatable, Sendable {
    public var id: String

    public init(id: String) {
        self.id = id
    }
}
