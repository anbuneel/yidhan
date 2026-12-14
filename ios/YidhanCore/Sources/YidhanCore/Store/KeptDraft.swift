import Foundation

/// Words a lock-time or background save could not store, kept so they are not lost
/// (issue 353). The open note's title and body as the editor held them, and the content
/// hash the editor's words were based on.
///
/// Plain text only in memory. On disk it is always the sealed form (`KeptDraftCipher`),
/// written by `KeptDrafts` in the store.
public struct KeptDraft: Equatable, Sendable {
    public let noteId: LowercaseUUID
    public let title: String
    /// The body as the editor serializes it for a save.
    public let html: String
    /// The content hash the words were based on. Nil for a note that was never saved.
    public let basedOn: String?
    /// When the draft was kept, in whole milliseconds since 1970.
    public let keptAt: Int64

    public init(noteId: LowercaseUUID, title: String, html: String, basedOn: String?, keptAt: Int64) {
        self.noteId = noteId
        self.title = title
        self.html = html
        self.basedOn = basedOn
        self.keptAt = keptAt
    }
}

/// A kept draft as it is stored: an IV and the sealed words. Nothing in it is plain text.
public struct SealedKeptDraft: Equatable, Sendable {
    public static let format = 1
    /// Base64 of the 12-byte IV.
    public let iv: String
    /// Base64 of `ciphertext || tag`.
    public let ciphertext: String

    public init(iv: String, ciphertext: String) {
        self.iv = iv
        self.ciphertext = ciphertext
    }
}

/// Seals and opens kept drafts with the vault key, as the note cipher seals notes: one
/// AES-256-GCM seal with a fresh random IV, no new primitive.
///
/// The AAD is `kept-draft:<noteId>:<userId>`. A note row's AAD is `<noteId>:<userId>`,
/// so a draft never opens as a note row and a note row never opens as a draft, and a
/// draft opens only for its own note of its own user.
public enum KeptDraftCipher {
    public enum Failure: Error, Equatable, Sendable {
        /// The key is wiped, or the words could not be sealed.
        case cannotSeal
        /// Wrong key, wrong note or user, changed bytes, or not a kept draft.
        case cannotOpen
    }

    private struct Payload: Codable {
        var title: String
        var content: String
        var basedOn: String?
        var keptAt: Int64
    }

    public static func seal(_ draft: KeptDraft, userId: LowercaseUUID, keys: MasterKey) throws(Failure) -> SealedKeptDraft {
        try seal(draft, userId: userId, keys: keys, iv: AESGCM.randomIV())
    }

    static func seal(_ draft: KeptDraft, userId: LowercaseUUID, keys: MasterKey, iv: Data) throws(Failure) -> SealedKeptDraft {
        guard let key = try? keys.encryptionKey else { throw .cannotSeal }
        let payload = Payload(title: draft.title, content: draft.html, basedOn: draft.basedOn, keptAt: draft.keptAt)
        guard let plaintext = try? JSONEncoder().encode(payload),
              let sealed = try? AESGCM.seal(plaintext, key: key, iv: iv, aad: aad(noteId: draft.noteId, userId: userId))
        else { throw .cannotSeal }
        return SealedKeptDraft(iv: Base64.encode(iv), ciphertext: Base64.encode(sealed))
    }

    public static func open(_ sealed: SealedKeptDraft, noteId: LowercaseUUID, userId: LowercaseUUID, keys: MasterKey) throws(Failure) -> KeptDraft {
        guard let key = try? keys.encryptionKey,
              let iv = Base64.decode(sealed.iv),
              let bytes = Base64.decode(sealed.ciphertext),
              let plaintext = try? AESGCM.open(bytes, key: key, iv: iv, aad: aad(noteId: noteId, userId: userId)),
              let payload = try? JSONDecoder().decode(Payload.self, from: plaintext),
              !keys.isWiped
        else { throw .cannotOpen }
        return KeptDraft(noteId: noteId, title: payload.title, html: payload.content, basedOn: payload.basedOn, keptAt: payload.keptAt)
    }

    static func aad(noteId: LowercaseUUID, userId: LowercaseUUID) -> Data {
        Data("kept-draft:\(noteId.value):\(userId.value)".utf8)
    }
}

extension NoteForEditing {
    /// A new, empty note with a given id: the note a kept draft of a never-saved note
    /// is restored into, so its first save creates the row under the same id.
    public static func newNote(noteId: LowercaseUUID, userId: LowercaseUUID) -> NoteForEditing {
        NoteForEditing(
            noteId: noteId,
            userId: userId,
            title: "",
            note: EditableNote(storedHTML: "", document: EditableDocument(blocks: [])),
            isNew: true
        )
    }
}

extension NoteAutosaver {
    /// The words on screen now, as a save would write them: the title as typed and the
    /// body serialized for a save. Nil when the screen holds no unsaved words.
    public var unsavedWords: (title: String, html: String)? {
        guard holdsUnsavedWords else { return nil }
        return (title, currentHTML)
    }
}

extension EditorSession {
    /// Loads a kept draft's body into the editor as unsaved words (issue 353). The
    /// baseline stays the stored note, so the autosaver sees a change and saves it.
    /// Marked text is dropped.
    public func loadUnsaved(_ note: EditableNote) {
        markedRange = nil
        engine.load(note)
        contentDidChange()
    }
}
