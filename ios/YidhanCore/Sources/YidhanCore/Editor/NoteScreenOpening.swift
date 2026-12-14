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
