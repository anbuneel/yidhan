import Foundation

// The server side of a sync pull (milestone 168, session 3).
//
// `NotePullServer` is the list of reads the web's `doPullRemoteChanges`
// (`src/services/syncEngine.ts`) and `reconcileNoteTags` (`src/services/noteTagSync.ts`)
// make, one page at a time. Each is a GET. The paging loop and every rule about what to
// do with the rows live in `SyncPuller` (YidhanStore). The only real server is
// `SupabaseNoteWriteServer` (YidhanSupabase); tests use a fake PostgREST.
//
// Nothing here holds or needs a key. Rows are ciphertext and are stored as they come.

/// The reads one pull makes. Every method throws `SyncFailure`, mapped from the HTTP
/// status and the Postgres or PostgREST code only. A refusal that is not the server's
/// answer (another account signed in, the session ended, editing not allowed) has
/// `isCancellation` set, and nothing was sent.
///
/// Each method reads one page: `offset` rows skipped, at most `limit` returned. The
/// order is fixed, so pages do not overlap or skip rows while nothing changes.
public protocol NotePullServer: Sendable {
    /// The user every request is sent as.
    var userId: LowercaseUUID { get }

    /// `from('notes').select('*')[.gt('updated_at', after)].order('id').range(...)`
    func notesPage(updatedAfter: String?, offset: Int, limit: Int) async throws -> [ServerNoteRow]
    /// `from('notes').select('id').order('id').range(...)`, the note membership scan.
    func noteIdsPage(offset: Int, limit: Int) async throws -> [String]
    /// `from('tags').select('*')[.gt('updated_at', after)].order('id').range(...)`
    func tagsPage(updatedAfter: String?, offset: Int, limit: Int) async throws -> [ServerTagVersion]
    /// `from('tags').select('id').order('id').range(...)`, the tag membership scan.
    func tagIdsPage(offset: Int, limit: Int) async throws -> [String]
    /// `from('note_tags').select('note_id, tag_id').order('note_id').order('tag_id').range(...)`,
    /// the link scan `reconcileNoteTags` makes.
    func noteTagsPage(offset: Int, limit: Int) async throws -> [ServerNoteTagRow]
}

/// One `id` column row, as a membership scan reads it.
public struct ServerIdRow: Decodable, Equatable, Sendable {
    public var id: String

    public init(id: String) {
        self.id = id
    }
}
