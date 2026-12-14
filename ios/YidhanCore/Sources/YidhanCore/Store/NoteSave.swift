import Foundation

// The save pipeline (milestone 167, session 6): the editor's HTML and the title,
// validated as the web validates them, encrypted under the held key with the note's AAD,
// and handed to the local store as one `NoteWrite`. The store writes the row and the
// queue entry in one transaction.
//
// Web reference: `createEncryptedNote` and `updateEncryptedNote` in
// `src/services/encryptedNotes.ts`.

/// A note the editor may open and save: it decrypted whole and passed the fidelity gate,
/// or it is new. There is no public initializer, so a locked note (ciphertext that did
/// not open) and a read-only note (the gate refused it) have no value to save with.
public struct NoteForEditing: Sendable {
    public let noteId: LowercaseUUID
    public let userId: LowercaseUUID
    /// The decrypted title, as stored. Empty for a new note.
    public let title: String
    /// The body the editor opens.
    public let note: EditableNote
    /// True for a note that has no row yet. Its first save creates the row.
    public let isNew: Bool

    init(noteId: LowercaseUUID, userId: LowercaseUUID, title: String, note: EditableNote, isNew: Bool) {
        self.noteId = noteId
        self.userId = userId
        self.title = title
        self.note = note
        self.isNew = isNew
    }

    /// A new, empty note with a fresh lowercase id. It may save as empty.
    public static func newNote(userId: LowercaseUUID) -> NoteForEditing {
        NoteForEditing(
            noteId: LowercaseUUID(UUID()),
            userId: userId,
            title: "",
            note: EditableNote(storedHTML: "", document: EditableDocument(blocks: [])),
            isNew: true
        )
    }

    /// What opening a stored row for editing gives.
    public enum Opening: Sendable {
        case editable(NoteForEditing)
        /// The note decrypted, but the editor cannot keep it byte for byte. "Edit this
        /// note on the web." Never saved from iOS.
        case readOnly(ReadOnlyReason)
        /// The ciphertext did not open, or the key is wiped. A locked card. Never saved
        /// over: an empty save would destroy ciphertext another device can still read.
        case locked
    }

    /// Decrypts a stored row and runs the fidelity gate on its body. A plaintext row
    /// throws, as every read does.
    public static func open(
        _ fields: StoredNoteFields,
        noteId: LowercaseUUID,
        userId: LowercaseUUID,
        keys: MasterKey
    ) throws(PlaintextNoteError) -> Opening {
        let read = try NoteCipher.read(fields, noteId: noteId, userId: userId, keys: keys)
        guard !read.decryptionFailed else { return .locked }
        switch FidelityGate.open(read.content) {
        case .editable(let note):
            return .editable(NoteForEditing(noteId: noteId, userId: userId, title: read.title, note: note, isNew: false))
        case .readOnly(let reason):
            return .readOnly(reason)
        }
    }
}

/// One encrypted save, ready for the store: the row's new ciphertext and what the queue
/// entry needs. Only `NoteSavePipeline.prepare` makes one, so nothing unvalidated or
/// unencrypted can reach a store.
public struct NoteWrite: Sendable {
    public let noteId: LowercaseUUID
    public let userId: LowercaseUUID
    public let encrypted: EncryptedNote
    /// The note had no row when the editor opened it. If the store has no row either,
    /// this write creates one; otherwise it updates. A write for a note that is not new
    /// and has no row is refused, as `updateEncryptedNote` refuses it.
    public let isNewNote: Bool
    /// The save time, as the row's `updatedAt` and `localUpdatedAt` and the queue entry's
    /// `createdAt`.
    public let savedAt: Date

    init(noteId: LowercaseUUID, userId: LowercaseUUID, encrypted: EncryptedNote, isNewNote: Bool, savedAt: Date) {
        self.noteId = noteId
        self.userId = userId
        self.encrypted = encrypted
        self.isNewNote = isNewNote
        self.savedAt = savedAt
    }
}

/// Where a `NoteWrite` goes: the local notes table and sync queue. `YidhanStore`
/// implements it over GRDB. It must write the row and the queue entry in one
/// transaction, and refuse every write for a user `EditingPermission` does not allow.
public protocol NoteWriteStore: AnyObject {
    /// The signed-in user this store belongs to. One store per user.
    var userId: LowercaseUUID { get }
    func apply(_ write: NoteWrite) throws
}

/// Why a save did not happen. The words stay on screen in every case.
public enum NoteSaveError: Error, Equatable, Sendable {
    /// The key is wiped or gone (locked, auto-locked or signed out), or belongs to
    /// another user.
    case locked
    /// The trimmed title is over 200 UTF-16 code units.
    case titleTooLong
    /// The body is over 500,000 UTF-16 code units.
    case contentTooLong
}

public enum NoteSavePipeline {
    /// Validates and encrypts one save. Throws before anything is written.
    ///
    /// The web also runs the body through `sanitizeHtml` before it encrypts. Here the body
    /// is `NoteHTMLSerializer.serializeForSave` output, which can hold only the v1 subset
    /// (paragraphs, headings 1 to 3, lists, hard breaks, bold, italic), or the stored
    /// bytes of a note the fidelity gate let through unchanged. Neither has anything for
    /// the sanitizer to remove.
    public static func prepare(
        title: String,
        html: String,
        for note: NoteForEditing,
        keys: MasterKey,
        keysUserId: LowercaseUUID,
        now: Date
    ) throws(NoteSaveError) -> NoteWrite {
        try prepare(title: title, html: html, for: note, keys: keys, keysUserId: keysUserId, now: now, iv: nil)
    }

    /// `iv` is for the vector writer only. A caller never picks the IV.
    static func prepare(
        title: String,
        html: String,
        for note: NoteForEditing,
        keys: MasterKey,
        keysUserId: LowercaseUUID,
        now: Date,
        iv: Data?
    ) throws(NoteSaveError) -> NoteWrite {
        guard keysUserId == note.userId, !keys.isWiped else { throw .locked }
        let validated: ValidatedNote
        do {
            validated = try ValidatedNote(title: title, content: html)
        } catch .titleTooLong {
            throw .titleTooLong
        } catch {
            throw .contentTooLong
        }
        let encrypted: EncryptedNote
        do {
            if let iv {
                encrypted = try NoteCipher.encrypt(validated, noteId: note.noteId, userId: note.userId, keys: keys, iv: iv)
            } else {
                encrypted = try NoteCipher.encrypt(validated, noteId: note.noteId, userId: note.userId, keys: keys)
            }
        } catch {
            // `KeyMemoryError.wiped`: the key was wiped before or while it was read.
            throw .locked
        }
        return NoteWrite(noteId: note.noteId, userId: note.userId, encrypted: encrypted, isNewNote: note.isNew, savedAt: now)
    }

    /// The web's `isBlank` (`Editor.tsx`): no title, and no body beyond empty paragraphs,
    /// whitespace and line breaks.
    public static func isBlank(title: String, html: String) -> Bool {
        guard NoteValidation.ecmaScriptTrim(title).isEmpty else { return false }
        // The web's pattern: /^(?:\s|<p>(?:\s|<br\s*\/?>)*<\/p>)*$/
        return html.wholeMatch(of: /(?:\s|<p>(?:\s|<br\s*\/?>)*<\/p>)*/) != nil
    }
}
