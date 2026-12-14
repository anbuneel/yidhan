import Foundation

/// What the note screen shows for a stored row (milestone 167, session 5): the fidelity
/// gate and the editing switch, decided once, before anything is on screen.
///
/// - `.editable`: the note decrypted whole, passed the gate, and this account may edit.
///   Only this case holds a `NoteForEditing`, so only it can reach the editor and the
///   autosaver.
/// - `.readOnly`: the note decrypted, but the editor cannot keep it byte for byte, or
///   this account may not edit on iPhone yet. It holds the decrypted title and HTML for
///   the reader, and no value a save could use.
/// - `.locked`: the ciphertext did not open. Nothing to show, nothing to save.
public enum NoteScreenOpening: Sendable {
    case editable(NoteForEditing)
    case readOnly(ReadOnlyNote)
    case locked

    /// Opens a stored row for the screen. A plaintext row throws, as every read does.
    public static func open(
        _ fields: StoredNoteFields,
        noteId: LowercaseUUID,
        userId: LowercaseUUID,
        keys: MasterKey,
        mayEdit: Bool
    ) throws(PlaintextNoteError) -> NoteScreenOpening {
        let read = try NoteCipher.read(fields, noteId: noteId, userId: userId, keys: keys)
        guard !read.decryptionFailed else { return .locked }
        switch FidelityGate.open(read.content) {
        case .editable(let note):
            guard mayEdit else { return .readOnly(ReadOnlyNote(title: read.title, html: read.content, why: .editingOff)) }
            return .editable(NoteForEditing(noteId: noteId, userId: userId, title: read.title, note: note, isNew: false))
        case .readOnly(let reason):
            return .readOnly(ReadOnlyNote(title: read.title, html: read.content, why: .outsideSubset(reason)))
        }
    }
}

/// A note the screen shows in the reader.
public struct ReadOnlyNote: Sendable {
    public enum Why: Equatable, Sendable {
        /// The note uses something the iPhone editor does not edit yet, or is not stored
        /// in the form the editor writes.
        case outsideSubset(ReadOnlyReason)
        /// Editing on iPhone is on only for the test account until sync is finished (168).
        case editingOff
    }

    public let title: String
    public let html: String
    public let why: Why
}

/// The words the read-only and locked screens use.
public enum NoteScreenCopy {
    /// The plan's wording for a note the editor cannot keep byte for byte.
    public static let editOnWeb = "Edit this note on the web"
    public static let whyButton = "Why?"

    /// A plain reason, shown only when the writer asks.
    public static func reason(_ why: ReadOnlyNote.Why) -> String {
        switch why {
        case .editingOff:
            return "Editing on iPhone is not on for this account yet."
        case .outsideSubset(let reason):
            switch reason {
            case .taskList: return "This note has a task list."
            case .codeBlock, .inlineCode: return "This note has code formatting."
            case .blockquote: return "This note has a quote."
            case .horizontalRule: return "This note has a divider line."
            case .headingLevel: return "This note has a small heading."
            case .textAlign: return "This note has centred or aligned text."
            case .nestedList: return "This note has a list inside a list."
            case .listItemContent: return "This note has a list item with more than one paragraph."
            case .underline: return "This note has underlined text."
            case .strike: return "This note has struck-through text."
            case .link: return "This note has a link."
            case .highlight: return "This note has highlighted text."
            case .unparseable, .emptyList, .otherElement, .attribute, .looseContent, .whitespace, .notStoredForm:
                return "This note has formatting the iPhone editor cannot keep exactly."
            }
        }
    }
}

/// The words of the editable screen's status line, failure banner and close question.
/// The status line, banner and button words are the web's (`saveStatus.ts`, the save
/// error banner in `Editor.tsx`). The status line never says "Synced": that needs a
/// server-confirmed hash, which 168 brings.
public enum NoteSaveCopy {
    public static let notSaved = "Not saved"
    public static let savedHere = "Saved here"
    /// The web's `getSaveLabel`: only once the server confirmed this content's hash.
    public static let synced = "Synced"
    public static let retry = "Retry"
    public static let copy = "Copy"
    public static let copyFailed = "Could not copy — select the text and copy it by hand."
    /// The web's `VaultLockedSaveError` message.
    public static let lockedDetail = "Unlock your notes before retrying. You can copy this draft."

    /// iOS's own words: the web has no close question, because its tab keeps the draft.
    public static let leaveTitle = "This note is not saved"
    public static let leaveMessage = "Your latest words are only on this screen. Copy them before you leave, or stay and retry."
    public static let leaveCopy = "Copy and leave"
    public static let leaveAnyway = "Leave without saving"
    public static let stay = "Stay"

    /// The status line for a state. Nil while an edit waits for its save, so the line
    /// claims nothing it cannot back. "Synced" only when `serverConfirmed`: the stored
    /// row is `synced` and its content hash is the one the server confirmed, as the
    /// web's `getSaveLabel` decides. Never before the server's answer.
    public static func status(_ state: NoteAutosaver.State, holdsUnsavedWords: Bool, serverConfirmed: Bool = false) -> String? {
        switch state {
        case .failed: return notSaved
        case .savedLocally, .idle, .saving:
            guard !holdsUnsavedWords else { return nil }
            return serverConfirmed && state != .saving ? synced : savedHere
        }
    }

    /// The second line of the banner. The web shows one only for a locked vault; iOS also
    /// shows the web's validation message for a title or body over its limit, which the
    /// web shows nowhere.
    public static func detail(_ failure: NoteAutosaverFailure) -> String? {
        switch failure {
        case .locked: return lockedDetail
        case .titleTooLong: return NoteTitleRule.tooLongMessage
        case .contentTooLong: return "Content must be less than \(NoteValidation.maxContentUTF16Count) characters"
        case .wrongStore, .writeFailed: return nil
        }
    }
}
