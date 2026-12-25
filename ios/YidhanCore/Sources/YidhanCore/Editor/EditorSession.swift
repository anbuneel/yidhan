import Foundation

/// One open note in the editor: the engine over the text storage, and the change test.
///
/// "Changed" is never a flag that an event sets. It is a byte compare of the current
/// model against the stored HTML, worked out when asked. So moving the caret, selecting,
/// scrolling, or choosing bold with nothing typed cannot make a note changed, and undo
/// back to the opened text reads as unchanged.
///
/// While an input method is composing, its marked text sits in the storage but is not
/// part of the note: `document` leaves it out until it is committed.
public final class EditorSession {
    public let engine: EditorEngine
    public private(set) var tracker: EditorChangeTracker

    /// Uncommitted input-method text, as the text view reports it. Nil when none.
    public var markedRange: NSRange? {
        didSet { if markedRange != oldValue { cached = nil } }
    }

    private var contentVersion = 0
    private var cached: (version: Int, document: EditableDocument)?

    public init(note: EditableNote, storage: NSMutableAttributedString) {
        engine = EditorEngine(note: note, storage: storage)
        tracker = EditorChangeTracker(note: note)
    }

    /// Tests use this to count calls to the serializer.
    init(note: EditableNote, storage: NSMutableAttributedString, serializeForSave: @escaping @Sendable (EditableDocument) -> String) {
        engine = EditorEngine(note: note, storage: storage)
        tracker = EditorChangeTracker(note: note, serializeForSave: serializeForSave)
    }

    /// The app calls this after every change to the storage's characters or semantic
    /// attributes.
    public func contentDidChange() {
        contentVersion += 1
        cached = nil
    }

    /// The model, without any marked text.
    public var document: EditableDocument {
        if let cached, cached.version == contentVersion { return cached.document }
        let document: EditableDocument
        if let markedRange, markedRange.length > 0, NSMaxRange(markedRange) <= engine.storage.length {
            let committed = NSMutableAttributedString(attributedString: engine.storage)
            committed.deleteCharacters(in: markedRange)
            document = EditorText.document(from: committed, lastBlock: engine.lastBlock, lastQuotes: engine.lastQuotes, lastAlign: engine.lastAlign, emptyIsNoBlocks: engine.emptyIsNoBlocks)
        } else {
            document = engine.document
        }
        cached = (contentVersion, document)
        return document
    }

    public var isChanged: Bool { tracker.isChanged(document) }

    /// The HTML to save, or nil when nothing changed. 167-6 calls this from autosave
    /// and when the note closes.
    public func takeSave() -> String? {
        tracker.takeSave(document)
    }

    /// Replaces the whole document with another version of the note, from outside the
    /// editor (a change pulled from another device, 168-4). The new version is the
    /// baseline: it reads as unchanged, so it is not saved back. Marked text is dropped.
    /// The app clears its undo history at the same time, so Undo cannot bring the
    /// replaced text back.
    public func replaceDocument(with note: EditableNote) {
        markedRange = nil
        engine.load(note)
        tracker = EditorChangeTracker(note: note, serializeForSave: tracker.serializeForSaveFunction)
        contentDidChange()
    }
}
