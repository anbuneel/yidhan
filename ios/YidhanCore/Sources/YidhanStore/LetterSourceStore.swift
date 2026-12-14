import Foundation
import GRDB
import YidhanCore

// What a letter is made from (172-3): the note as saved and confirmed by the server,
// with its tags. Read from the local store in one transaction.

extension LocalNoteDatabase {
    /// The note as a letter would carry it, or why it may not be shared. A note is
    /// shared only when all of these hold:
    /// - its row is here, is this store's user's, and is not in the trash;
    /// - the server confirmed its content (`synced`, and the confirmed hash is the
    ///   stored one), it has no conflict record, and nothing for it is queued;
    /// - each of its tag links and tags is synced;
    /// - it opens with `keys`.
    ///
    /// Reads only. The title and content are the stored ones, as the editor saved them.
    public func letterSource(noteId: LowercaseUUID, keys: MasterKey, keysUserId: LowercaseUUID) throws -> LetterSourceRead {
        struct Read {
            var row: StoredNoteRow?
            var hasConflict = false
            var queued = false
            var tags: [(name: String, color: String, synced: Bool)] = []
            var linksSynced = true
        }
        let read: Read = try queue.read { db in
            var read = Read()
            read.row = try Row.fetchOne(db, sql: "SELECT * FROM notes WHERE id = ?", arguments: [noteId.value]).map(StoredNoteRow.init(row:))
            guard read.row != nil else { return read }
            read.hasConflict = try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM noteConflicts WHERE noteId = ?)", arguments: [noteId.value]) ?? false
            read.queued = try Bool.fetchOne(db, sql: """
                SELECT EXISTS (
                  SELECT 1 FROM syncQueue
                  WHERE (entityType = 'note' AND entityId = ?) OR (entityType = 'noteTag' AND entityId LIKE ? ESCAPE '\\')
                )
                """, arguments: [noteId.value, noteId.value + ":%"]) ?? false
            read.linksSynced = try Bool.fetchOne(db, sql: "SELECT NOT EXISTS (SELECT 1 FROM noteTags WHERE noteId = ? AND syncStatus <> 'synced')", arguments: [noteId.value]) ?? false
            read.tags = try Row.fetchAll(db, sql: """
                SELECT tags.name, tags.color, tags.syncStatus FROM noteTags
                JOIN tags ON tags.id = noteTags.tagId
                WHERE noteTags.noteId = ?
                """, arguments: [noteId.value]).map { ($0["name"], $0["color"], ($0["syncStatus"] as String) == "synced") }
            // A link whose tag is not here is not something the server confirmed.
            let linkCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM noteTags WHERE noteId = ?", arguments: [noteId.value]) ?? 0
            if linkCount != read.tags.count { read.linksSynced = false }
            return read
        }
        guard let row = read.row else { return .refused(.missing) }
        guard row.userId == userId.value, keysUserId == userId else { return .refused(.otherUser) }
        guard row.deletedAt == nil else { return .refused(.trashed) }
        if row.syncStatus == "conflict" || read.hasConflict { return .refused(.conflict) }
        guard row.syncStatus == "synced", row.confirmedContentHash == row.contentHash, !read.queued,
              read.linksSynced, read.tags.allSatisfy(\.synced) else {
            return .refused(.notSynced)
        }
        let opened: ReadNote
        do {
            opened = try NoteCipher.read(row.fields, noteId: noteId, userId: userId, keys: keys)
        } catch {
            return .refused(.locked)
        }
        guard !opened.decryptionFailed else { return .refused(.locked) }
        let tags = read.tags
            .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
            .map { LetterTag(name: $0.name, color: $0.color) }
        return .ready(LetterSource(noteId: noteId, title: opened.title, content: opened.content, tags: tags, contentHash: row.contentHash))
    }
}

extension NoteSyncSession {
    /// The `note_shares` gateway, while this session is open. Nil when the parts have
    /// none or the session closed.
    public var letterServer: (any LetterServer)? {
        isClosed ? nil : parts.letters
    }

    /// What the note screen's share control needs: the gateway and the site links open
    /// on. Nil, and the control hidden, when the session has no gateway or closed, or
    /// the build's `YIDHAN_LETTER_HOST` is empty or not a bare host name.
    public func letterEntry(infoDictionary: [String: Any]?) -> LetterEntry? {
        guard let server = letterServer, let origin = LetterOrigin(infoDictionary: infoDictionary) else { return nil }
        return LetterEntry(server: server, origin: origin)
    }

    /// The note as a letter would carry it, checked against the open note screen.
    /// - `.closed` once the session closed or when no key is held;
    /// - the store's refusal, if it has one (`.otherUser` when the keys are another
    ///   user's);
    /// - `.unsavedWords` when the open editor holds words the store does not have;
    /// - `.notOnScreen` when the stored version is not the one the editor's words are
    ///   based on (`editor.basedOn`): another device's copy arrived and the screen did
    ///   not take it, or no editor is open. The stored version would then be shared in
    ///   place of the words on screen.
    public func letterSource(
        _ noteId: LowercaseUUID,
        keys: MasterKey?,
        keysUserId: LowercaseUUID?,
        editor: EditorNoteStore?,
        editorHoldsUnsavedWords: Bool
    ) -> LetterSourceRead {
        guard !isClosed, let keys, let keysUserId else { return .refused(.closed) }
        let read: LetterSourceRead
        do {
            read = try store.letterSource(noteId: noteId, keys: keys, keysUserId: keysUserId)
        } catch {
            return .refused(.closed)
        }
        guard case .ready(let source) = read else { return read }
        if editorHoldsUnsavedWords { return .refused(.unsavedWords) }
        guard let shown = editor?.basedOn, shown == source.contentHash else { return .refused(.notOnScreen) }
        return read
    }
}

/// The share control's gateway and link site, for one open session.
public struct LetterEntry: Sendable {
    public let server: any LetterServer
    public let origin: LetterOrigin
}
