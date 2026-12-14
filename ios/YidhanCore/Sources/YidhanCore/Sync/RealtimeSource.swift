import Foundation

// Realtime, the server side (milestone 168, session 4).
//
// The web subscribes to three `postgres_changes` channels: `notes` and `tags` filtered on
// `user_id`, and `note_tags`, which has no `user_id` column and is scoped by row-level
// security (`subscribeToNotes` in `notes.ts`, `subscribeToTags` in `tags.ts`,
// `subscribeToNoteTags` in `noteTagSync.ts`). `RealtimeSource` is that list of streams.
// The real one is `SupabaseRealtimeSource` (YidhanSupabase); tests use a fake that never
// opens a socket. Every rule about what an event may change lives in the store
// (`SyncRealtimeStore.swift`) and the engine (`SyncEngine+Realtime.swift`).
//
// Nothing here holds or needs a key. Rows are ciphertext.

/// One change another device, or this one, made on the server.
public enum RealtimeEvent: Equatable, Sendable {
    /// A `notes` INSERT or UPDATE: the new row, as sent.
    case noteUpserted(ServerNoteRow)
    /// A `notes` DELETE. Only the id is known.
    case noteDeleted(id: String)
    /// A `tags` INSERT or UPDATE.
    case tagUpserted(ServerTagVersion, userId: String?)
    /// A `tags` DELETE.
    case tagDeleted(id: String)
    /// Any `note_tags` change. The web re-reads the one note's links rather than trust
    /// the event's row, and so does iOS.
    case noteTagsChanged(noteId: String)
}

/// The three realtime streams for one user.
public protocol RealtimeSource: Sendable {
    /// The user the streams are for.
    var userId: LowercaseUUID { get }

    /// Opens the streams. Events arrive on `handler`, one at a time, in the order the
    /// server sent them on each stream. Throws when the streams could not be opened;
    /// then nothing was subscribed.
    func subscribe(_ handler: @escaping @Sendable (RealtimeEvent) -> Void) async throws -> any RealtimeHandle

    /// As `subscribe(_:)`, and calls `onEnded` at most once if the streams stop later
    /// without a `cancel()`: the server closed a channel, or the channel failed. Not
    /// called after `cancel()`. A source that cannot tell never calls it.
    func subscribe(
        _ handler: @escaping @Sendable (RealtimeEvent) -> Void,
        onEnded: @escaping @Sendable () -> Void
    ) async throws -> any RealtimeHandle
}

extension RealtimeSource {
    public func subscribe(
        _ handler: @escaping @Sendable (RealtimeEvent) -> Void,
        onEnded: @escaping @Sendable () -> Void
    ) async throws -> any RealtimeHandle {
        try await subscribe(handler)
    }
}

/// Open streams. `cancel()` closes them; no event is delivered after it returns.
public protocol RealtimeHandle: Sendable {
    func cancel() async
}

/// The per-note link read a `note_tags` event leads to (`reconcileNoteTags(userId,
/// noteId)` in `noteTagSync.ts`).
public protocol NoteLinkReader: Sendable {
    var userId: LowercaseUUID { get }

    /// `from('note_tags').select('note_id, tag_id').eq('note_id', id)[.gt('tag_id', after)].order('tag_id').limit(n)`.
    func noteTagsPage(forNote noteId: String, afterTagId: String?, limit: Int) async throws -> [ServerNoteTagRow]
}
