import Foundation
import Testing
@testable import YidhanCore

/// Builders for editor tests. Typing is simulated the way UIKit does it: the typed text
/// takes the engine's typing attributes, goes straight into the storage, and the app's
/// storage delegate then runs `normalize`.
enum EditorKit {
    struct NotEditable: Error { let reason: ReadOnlyReason }

    static func note(_ html: String) throws -> EditableNote {
        switch FidelityGate.open(html) {
        case .editable(let note): return note
        case .readOnly(let reason): throw NotEditable(reason: reason)
        }
    }

    static func session(_ html: String) throws -> EditorSession {
        EditorSession(note: try note(html), storage: NSMutableAttributedString())
    }

    /// What UIKit does for a keystroke inside a paragraph.
    static func type(_ text: String, at location: Int, in session: EditorSession) {
        let engine = session.engine
        let attributes = engine.typingAttributes(at: NSRange(location: location, length: 0))
        engine.storage.replaceCharacters(in: NSRange(location: location, length: 0), with: NSAttributedString(string: text, attributes: attributes))
        engine.normalize(NSRange(location: location, length: (text as NSString).length))
        session.contentDidChange()
    }

    /// What UIKit does for Backspace inside a paragraph: it deletes the grapheme before
    /// the caret.
    static func deleteBackward(at location: Int, in session: EditorSession) {
        let engine = session.engine
        let range = engine.string.rangeOfComposedCharacterSequence(at: location - 1)
        engine.storage.deleteCharacters(in: range)
        engine.normalize(NSRange(location: range.location, length: 0))
        session.contentDidChange()
    }

    static func html(_ session: EditorSession) -> String {
        NoteHTMLSerializer.serialize(session.document)
    }

    static func saved(_ session: EditorSession) -> String {
        NoteHTMLSerializer.serializeForSave(session.document)
    }

    static func location(of text: String, in session: EditorSession) -> Int {
        let range = session.engine.string.range(of: text, options: .literal)
        precondition(range.location != NSNotFound, "\(text) not in the storage")
        return range.location
    }

    static func range(of text: String, in session: EditorSession) -> NSRange {
        let range = session.engine.string.range(of: text, options: .literal)
        precondition(range.location != NSNotFound, "\(text) not in the storage")
        return range
    }

    static func bytes(_ string: String) -> [UInt8] { Array(string.utf8) }
}

/// Counts calls to the serializer a session would save with.
final class SerializerSpy: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var calls: Int { lock.withLock { count } }

    var serializer: @Sendable (EditableDocument) -> String {
        { [self] document in
            lock.withLock { count += 1 }
            return NoteHTMLSerializer.serializeForSave(document)
        }
    }
}
