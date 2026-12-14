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
/// another device between two pages cannot shift a surviving row out of the read
/// (Codex finding on #348).
///
/// The two data reads page on `(updated_at, id)`, oldest first, with the raw server
/// timestamp as the key. A row another device writes while the read runs gets a newer
/// `updated_at`, so it moves to the end and is read on a later page. Paging on `id`
/// alone would miss it when its id falls in a range already read, while a later page
/// moved the cursor past it (review of #348). The id scans page on `id`.
public protocol NotePullServer: Sendable {
    /// The user every request is sent as.
    var userId: LowercaseUUID { get }

    /// `from('notes').select('*')[.gt('updated_at', after)][.or(key)].order('updated_at').order('id').limit(n)`,
    /// where the key is `or=(updated_at.gt."T",and(updated_at.eq."T",id.gt.I))`.
    func notesPage(updatedAfter: String?, after: PullPageKey?, limit: Int) async throws -> [ServerNoteRow]
    /// `from('notes').select('id')[.gt('id', afterId)].order('id').limit(n)`, the note
    /// membership scan.
    func noteIdsPage(afterId: String?, limit: Int) async throws -> [String]
    /// The tags read, paged as `notesPage`.
    func tagsPage(updatedAfter: String?, after: PullPageKey?, limit: Int) async throws -> [ServerTagVersion]
    /// `from('tags').select('*')[.gt('id', afterId)].order('id').limit(n)`: the tags read
    /// on a database whose `tags` has no `updated_at` yet (`42703`).
    func tagsPageById(afterId: String?, limit: Int) async throws -> [ServerTagVersion]
    /// `from('tags').select('id')[.gt('id', afterId)].order('id').limit(n)`, the tag
    /// membership scan.
    func tagIdsPage(afterId: String?, limit: Int) async throws -> [String]
    /// `from('note_tags').select('note_id, tag_id')[.or(after)].order('note_id').order('tag_id').limit(n)`,
    /// the link scan `reconcileNoteTags` makes. `after` is the last link of the page
    /// before: `or=(note_id.gt.A,and(note_id.eq.A,tag_id.gt.B))`.
    func noteTagsPage(after: ServerNoteTagRow?, limit: Int) async throws -> [ServerNoteTagRow]
}

/// A data read's page key: the last row's raw `updated_at` and its id.
public struct PullPageKey: Equatable, Sendable {
    public let updatedAt: String
    public let id: String

    public init(updatedAt: String, id: String) {
        self.updatedAt = updatedAt
        self.id = id
    }
}

/// One `id` column row, as a membership scan reads it.
public struct ServerIdRow: Decodable, Equatable, Sendable {
    public var id: String

    public init(id: String) {
        self.id = id
    }
}
