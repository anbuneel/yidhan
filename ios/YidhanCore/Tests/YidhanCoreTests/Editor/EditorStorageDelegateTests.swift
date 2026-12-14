#if canImport(AppKit)
import AppKit
import Testing
@testable import YidhanCore

/// The app runs `normalize` from `NSTextStorage`'s delegate. AppKit has the same class,
/// so this runs that wiring on macOS.
@MainActor
@Suite("Editor: through a text storage delegate")
struct EditorStorageDelegateTests {
    final class Normalizer: NSObject, NSTextStorageDelegate {
        var engine: EditorEngine?
        func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range editedRange: NSRange, changeInLength delta: Int) {}
        func textStorage(_ textStorage: NSTextStorage, willProcessEditing editedMask: NSTextStorageEditActions, range editedRange: NSRange, changeInLength delta: Int) {
            engine?.normalize(editedRange)
        }
    }

    /// Found on the simulator: undo of a heading command on the last paragraph left its
    /// characters marked as a heading, because the delegate ran before `lastBlock` was
    /// put back.
    @Test func undoOfAHeadingOnTheLastParagraphPutsItsCharactersBack() throws {
        let storage = NSTextStorage()
        let session = EditorSession(note: try EditorKit.note("<p>a</p><p>last</p>"), storage: storage)
        let normalizer = Normalizer()
        normalizer.engine = session.engine
        storage.delegate = normalizer
        let opened = session.engine.snapshot()
        session.engine.setTextBlock(.heading(.two), for: NSRange(location: 3, length: 0))
        #expect(storage.attribute(.yidhanBlock, at: 3, effectiveRange: nil) as? String == "h2")
        session.engine.restore(opened)
        #expect(storage.attribute(.yidhanBlock, at: 3, effectiveRange: nil) as? String == "p")
        session.contentDidChange()
        #expect(!session.isChanged)
    }
}
#endif
