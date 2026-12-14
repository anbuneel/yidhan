// What the editor opens, and when it saves (milestone 167, session 3).
//
// The editor takes an `EditableNote`, and only `FidelityGate.open` makes one. A note the
// gate refused comes back as `.readOnly(reason)`, which holds no document, so there is
// no value to hand the editor. The compiler enforces the locked-note rule: never save
// over content you could not read whole.

/// A note that passed the fidelity gate: its stored HTML and the model that serializes
/// back to exactly those bytes. There is no public initializer.
public struct EditableNote: Sendable {
    /// The HTML as stored. `NoteHTMLSerializer.serialize(document)` gives these bytes.
    public let storedHTML: String
    public let document: EditableDocument

    init(storedHTML: String, document: EditableDocument) {
        self.storedHTML = storedHTML
        self.document = document
    }
}

/// What opening a note gives: something the editor can take, or a reason it cannot.
public enum NoteOpening: Sendable {
    case editable(EditableNote)
    case readOnly(ReadOnlyReason)
}

extension FidelityGate {
    /// The one way to get an `EditableNote`. Runs `check`, and keeps the stored HTML
    /// with the model so the editor's "changed" test compares against the right bytes.
    public static func open(_ storedHTML: String) -> NoteOpening {
        switch check(storedHTML) {
        case .editable(let document):
            .editable(EditableNote(storedHTML: storedHTML, document: document))
        case .readOnly(let reason):
            .readOnly(reason)
        }
    }
}

/// Decides whether the editor's document differs from what is stored, and gives the
/// HTML to save only when it does. An unedited note never reaches `serializeForSave`.
public struct EditorChangeTracker: Sendable {
    private enum Baseline: Sendable {
        /// The note as opened. Changed means `serialize` gives other bytes: the save
        /// rules are not applied, so an unedited note always reads unchanged.
        case opened(String)
        /// The last HTML this tracker gave out to save. Changed means a save now would
        /// write other bytes.
        case saved(String)
    }

    private var baseline: Baseline
    private let serializeForSave: @Sendable (EditableDocument) -> String
    var serializeForSaveFunction: @Sendable (EditableDocument) -> String { serializeForSave }

    public init(note: EditableNote) {
        self.init(note: note, serializeForSave: NoteHTMLSerializer.serializeForSave)
    }

    /// Tests pass a counting serializer, to show it is not called for an unedited note.
    init(note: EditableNote, serializeForSave: @escaping @Sendable (EditableDocument) -> String) {
        baseline = .opened(note.storedHTML)
        self.serializeForSave = serializeForSave
    }

    /// Byte compare, never `String ==`: composed and decomposed é are different notes.
    public func isChanged(_ document: EditableDocument) -> Bool {
        switch baseline {
        case .opened(let stored):
            !NoteHTMLSerializer.serialize(document).utf8.elementsEqual(stored.utf8)
        case .saved(let saved):
            !NoteHTMLSerializer.serializeForSave(document).utf8.elementsEqual(saved.utf8)
        }
    }

    /// The HTML to store for this document, or nil when nothing changed. After it
    /// returns HTML, that HTML is the new baseline.
    public mutating func takeSave(_ document: EditableDocument) -> String? {
        guard isChanged(document) else { return nil }
        let html = serializeForSave(document)
        baseline = .saved(html)
        return html
    }
}
