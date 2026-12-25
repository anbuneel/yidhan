import Foundation
import Testing
@testable import YidhanCore

/// Where the editor must do nothing. Written before the happy path (CLAUDE.md, "Test
/// where the feature should not fire").
///
/// Cases that need a real `UITextView` (scrolling, the input method's own marked-text
/// path, the caret on a 5,000-paragraph note) run in the app's debug self-check
/// (`ios/Yidhan/Debug/EditorSelfCheck.swift`) on the simulator.
@Suite("Editor: where it must not fire")
struct EditorShouldNotFireTests {
    static let editableCorpus: [WebNoteCorpus.Case] = WebNoteCorpus.loaded.cases.filter {
        if case .editable = FidelityGate.open($0.stored) { return true }
        return false
    }

    // MARK: Open, then close with no edit

    @Test func theCorpusHasEditableCases() {
        #expect(Self.editableCorpus.count > 100)
    }

    @Test(arguments: editableCorpus)
    func openThenCloseWithNoEditSavesNothingAndConvertsBackByteForByte(entry: WebNoteCorpus.Case) throws {
        let spy = SerializerSpy()
        let session = EditorSession(note: try EditorKit.note(entry.stored), storage: NSMutableAttributedString(), serializeForSave: spy.serializer)
        #expect(!session.isChanged)
        #expect(session.takeSave() == nil)
        #expect(spy.calls == 0, "serializeForSave ran for an unedited note")
        #expect(EditorKit.bytes(NoteHTMLSerializer.serialize(session.document)) == EditorKit.bytes(entry.stored))
    }

    /// The same for every document iOS itself writes, opened again.
    @Test func everySwiftWrittenDocumentReopensUnchanged() throws {
        for entry in SwiftNoteHTML.build() {
            let session = try EditorKit.session(entry.html)
            #expect(!session.isChanged, "\(entry.name)")
            #expect(EditorKit.bytes(EditorKit.html(session)) == EditorKit.bytes(entry.html), "\(entry.name)")
        }
    }

    // MARK: Caret, selection, and a mark with nothing typed

    @Test func caretMovesSelectionsAndAMarkWithNothingTypedChangeNothing() throws {
        let html = "<h1>Title</h1><p>Some <strong>bold</strong> text.</p><ul><li><p>item</p></li></ul><p></p>"
        let session = try EditorKit.session(html)
        let engine = session.engine
        let before = engine.snapshot().text
        for location in 0...engine.string.length {
            _ = engine.typingState(at: NSRange(location: location, length: 0))
            engine.clearPendingMarks(unlessAt: location)
        }
        _ = engine.typingState(at: NSRange(location: 0, length: engine.string.length))
        engine.toggleMark(.bold, at: NSRange(location: 3, length: 0))
        engine.toggleMark(.italic, at: NSRange(location: 3, length: 0))
        engine.clearPendingMarks(unlessAt: 9)
        session.contentDidChange()
        #expect(engine.storage.isEqual(to: before))
        #expect(!session.isChanged)
        #expect(session.takeSave() == nil)
    }

    @Test func aBlockCommandThatChangesNothingLeavesTheNoteUnchanged() throws {
        let session = try EditorKit.session("<h2>Two</h2><p>body</p>")
        #expect(!session.engine.setTextBlock(.heading(.two), for: NSRange(location: 1, length: 0)))
        #expect(!session.engine.setTextBlock(.paragraph, for: NSRange(location: EditorKit.location(of: "body", in: session), length: 0)))
        session.contentDidChange()
        #expect(!session.isChanged)
    }

    /// A heading command with the caret in a list item changes that item only: it
    /// leaves its list as a heading, as the web's `setNode` lifts it, and the items
    /// around it stay items. No `<li><h1>` is ever made.
    @Test func aHeadingCommandInAListItemChangesOnlyThatItem() throws {
        let session = try EditorKit.session("<ul><li><p>one</p></li><li><p>item</p></li><li><p>three</p></li></ul><p></p>")
        #expect(session.engine.setTextBlock(.heading(.one), for: NSRange(location: EditorKit.location(of: "item", in: session) + 1, length: 0)))
        session.contentDidChange()
        #expect(EditorKit.html(session) == "<ul><li><p>one</p></li></ul><h1>item</h1><ul><li><p>three</p></li></ul><p></p>")
    }

    // MARK: Marks do not leak; block commands touch only their blocks

    @Test func boldAtTheEndOfAParagraphDoesNotReachTheNext() throws {
        let session = try EditorKit.session("<p>plain <strong>bold</strong></p><p>next</p>")
        let engine = session.engine
        let next = EditorKit.location(of: "next", in: session)
        #expect(engine.typingState(at: NSRange(location: next, length: 0)).marks == [])
        #expect(engine.storage.attribute(.yidhanMarks, at: next - 1, effectiveRange: nil) == nil, "the \\n carries a mark")
        EditorKit.type("x", at: next, in: session)
        #expect(EditorKit.html(session) == "<p>plain <strong>bold</strong></p><p>xnext</p>")
    }

    @Test func italicAtTheEndOfAParagraphDoesNotReachAnEmptyNextParagraph() throws {
        let session = try EditorKit.session("<p><em>lean</em></p><p></p>")
        let end = session.engine.string.length
        #expect(session.engine.typingState(at: NSRange(location: end, length: 0)).marks == [])
        EditorKit.type("y", at: end, in: session)
        #expect(EditorKit.html(session) == "<p><em>lean</em></p><p>y</p>")
    }

    /// Bold on a selection across two paragraphs never marks the `\n` between them.
    @Test func boldAcrossParagraphsLeavesTheBoundaryUnmarked() throws {
        let session = try EditorKit.session("<p>one</p><p>two</p>")
        session.engine.toggleMark(.bold, at: NSRange(location: 0, length: 7))
        #expect(session.engine.storage.attribute(.yidhanMarks, at: 3, effectiveRange: nil) == nil)
        session.contentDidChange()
        #expect(EditorKit.html(session) == "<p><strong>one</strong></p><p><strong>two</strong></p>")
    }

    @Test func aHeadingCommandChangesOnlyTheCaretsBlock() throws {
        let session = try EditorKit.session("<p>a</p><p>b</p><p>c</p><p>d</p>")
        #expect(session.engine.setTextBlock(.heading(.one), for: NSRange(location: EditorKit.location(of: "b", in: session), length: 0)))
        session.contentDidChange()
        #expect(EditorKit.html(session) == "<p>a</p><h1>b</h1><p>c</p><p>d</p>")
    }

    @Test func aHeadingCommandChangesEveryBlockASelectionTouchesAndNoOthers() throws {
        let session = try EditorKit.session("<p>aa</p><p>bb</p><p>cc</p><p>dd</p>")
        // From inside "bb" to inside "cc".
        let start = EditorKit.location(of: "bb", in: session) + 1
        let end = EditorKit.location(of: "cc", in: session) + 1
        session.engine.setTextBlock(.heading(.three), for: NSRange(location: start, length: end - start))
        session.contentDidChange()
        #expect(EditorKit.html(session) == "<p>aa</p><h3>bb</h3><h3>cc</h3><p>dd</p>")
    }

    /// A selection that ends right after a `\n`, as UIKit's paragraph selection does,
    /// does not touch the next block.
    @Test func aSelectionEndingJustAfterANewlineLeavesTheNextBlockAlone() throws {
        let session = try EditorKit.session("<p>aa</p><p>bb</p><p>cc</p>")
        let bb = EditorKit.location(of: "bb", in: session)
        session.engine.setTextBlock(.heading(.two), for: NSRange(location: 0, length: bb))
        session.contentDidChange()
        #expect(EditorKit.html(session) == "<h2>aa</h2><p>bb</p><p>cc</p>")
        // One character into the next block does touch it.
        session.engine.setTextBlock(.heading(.two), for: NSRange(location: 0, length: bb + 1))
        session.contentDidChange()
        #expect(EditorKit.html(session) == "<h2>aa</h2><h2>bb</h2><p>cc</p>")
    }

    // MARK: Unicode keeps its bytes; carets never land inside a grapheme

    static let unicodeHTML = "<p>caf\u{E9} cafe\u{301}</p><p>\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} \u{1F1EE}\u{1F1F3} \u{1F44D}\u{1F3FD}</p><p>edit here</p>"

    @Test func composedDecomposedAndEmojiSurviveAnEditElsewhereByteForByte() throws {
        let session = try EditorKit.session(Self.unicodeHTML)
        let at = EditorKit.location(of: "here", in: session)
        EditorKit.type("x", at: at, in: session)
        let saved = try #require(session.takeSave())
        #expect(EditorKit.bytes(saved) == EditorKit.bytes("<p>caf\u{E9} cafe\u{301}</p><p>\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} \u{1F1EE}\u{1F1F3} \u{1F44D}\u{1F3FD}</p><p>edit xhere</p>"))
        // The two é are still different notes.
        #expect(!saved.utf8.elementsEqual(saved.precomposedStringWithCanonicalMapping.utf8))
    }

    @Test func aCaretTheEditorSetsSnapsOutOfEveryGrapheme() throws {
        let session = try EditorKit.session(Self.unicodeHTML)
        let string = session.engine.string
        let accent = string.range(of: "e\u{301}", options: .literal)
        #expect(EditorText.graphemeBoundary(atOrBefore: accent.location + 1, in: string) == accent.location)
        for sequence in ["\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}", "\u{1F1EE}\u{1F1F3}", "\u{1F44D}\u{1F3FD}"] {
            let range = string.range(of: sequence, options: .literal)
            for inside in (range.location + 1)..<NSMaxRange(range) {
                #expect(EditorText.graphemeBoundary(atOrBefore: inside, in: string) == range.location, "\(sequence) at \(inside)")
            }
            #expect(EditorText.graphemeBoundary(atOrBefore: NSMaxRange(range), in: string) == NSMaxRange(range))
        }
    }

    /// A hard break placed at an offset inside the decomposed é goes before the whole
    /// letter, so the accent never moves onto another character.
    @Test func anEditAtAnOffsetInsideAGraphemeLandsOutsideIt() throws {
        let session = try EditorKit.session("<p>cafe\u{301}</p>")
        let inside = EditorKit.location(of: "\u{301}", in: session)
        session.engine.insertHardBreak(replacing: NSRange(location: inside, length: 0))
        session.contentDidChange()
        #expect(EditorKit.bytes(EditorKit.html(session)) == EditorKit.bytes("<p>caf<br>e\u{301}</p>"))
    }

    @Test func boldOnPartOfAFlagCoversTheWholeFlag() throws {
        let session = try EditorKit.session("<p>a\u{1F1EE}\u{1F1F3}b</p>")
        // One unit of the four the flag takes.
        session.engine.toggleMark(.bold, at: NSRange(location: 2, length: 1))
        session.contentDidChange()
        #expect(EditorKit.bytes(EditorKit.html(session)) == EditorKit.bytes("<p>a<strong>\u{1F1EE}\u{1F1F3}</strong>b</p>"))
    }

    // MARK: Marked text

    @Test func markedTextIsNotPartOfTheNoteUntilCommitted() throws {
        let html = "<p>abc</p>"
        let spy = SerializerSpy()
        let session = EditorSession(note: try EditorKit.note(html), storage: NSMutableAttributedString(), serializeForSave: spy.serializer)
        // An input method puts "か" in the storage, marked.
        EditorKit.type("\u{304B}", at: 3, in: session)
        session.markedRange = NSRange(location: 3, length: 1)
        #expect(!session.isChanged)
        #expect(EditorKit.html(session) == html)
        #expect(session.takeSave() == nil)
        #expect(spy.calls == 0)
        // Committed.
        session.markedRange = nil
        session.contentDidChange()
        #expect(session.isChanged)
        #expect(EditorKit.html(session) == "<p>abc\u{304B}</p>")
    }

    @Test func markedTextAfterACommittedEditLeavesOnlyTheCommittedEdit() throws {
        let session = try EditorKit.session("<p>abc</p>")
        EditorKit.type("d", at: 3, in: session)
        EditorKit.type("\u{304B}\u{306A}", at: 4, in: session)
        session.markedRange = NSRange(location: 4, length: 2)
        #expect(EditorKit.html(session) == "<p>abcd</p>")
    }

    /// The last paragraph has no line end to hold its alignment or its quote, so the
    /// engine keeps them. A composition must not drop them.
    @Test func markedTextInACentredLastParagraphKeepsItCentred() throws {
        let html = "<p>one</p><p style=\"text-align: center;\">abc</p>"
        let session = try EditorKit.session(html)
        let end = session.engine.storage.length
        EditorKit.type("\u{304B}", at: end, in: session)
        session.markedRange = NSRange(location: end, length: 1)
        #expect(!session.isChanged)
        #expect(session.takeSave() == nil)
        #expect(EditorKit.html(session) == html)
    }

    @Test func markedTextInAQuotedLastParagraphStaysInTheQuote() throws {
        let session = try EditorKit.session("<p>abc</p>")
        #expect(session.engine.toggleBlockquote(for: NSRange(location: 3, length: 0)))
        session.contentDidChange()
        let before = session.document
        #expect(EditorKit.html(session).contains("<blockquote><p>abc</p></blockquote>"))
        EditorKit.type("\u{304B}", at: 3, in: session)
        session.markedRange = NSRange(location: 3, length: 1)
        #expect(session.document == before)
    }

    // MARK: Undo back to the opened state

    @Test func undoToTheOpenedStateReadsUnchanged() throws {
        let html = "<h1>Title</h1><p>one <em>two</em></p><ol><li><p>x</p></li></ol><p></p>"
        let spy = SerializerSpy()
        let session = EditorSession(note: try EditorKit.note(html), storage: NSMutableAttributedString(), serializeForSave: spy.serializer)
        let engine = session.engine
        let opened = engine.snapshot()
        engine.toggleMark(.bold, at: NSRange(location: 0, length: 5))
        engine.setTextBlock(.heading(.two), for: NSRange(location: 7, length: 0))
        engine.insertParagraphBreak(replacing: NSRange(location: 2, length: 0))
        engine.insertHardBreak(replacing: NSRange(location: 1, length: 0))
        session.contentDidChange()
        #expect(session.isChanged)
        engine.restore(opened)
        session.contentDidChange()
        #expect(!session.isChanged)
        #expect(session.takeSave() == nil)
        #expect(spy.calls == 0)
    }

    @Test func typingThenDeletingReadsUnchanged() throws {
        let session = try EditorKit.session("<p>abc</p><h2>head</h2>")
        let end = session.engine.string.length
        EditorKit.type("zz", at: end, in: session)
        #expect(session.isChanged)
        EditorKit.deleteBackward(at: end + 2, in: session)
        EditorKit.deleteBackward(at: end + 1, in: session)
        #expect(!session.isChanged)
    }

    // MARK: Lists come back byte for byte

    @Test func aDocumentWithListsEditedOnlyInAParagraphWritesItsListsBackByteForByte() throws {
        let bullets = "<ul><li><p>one</p></li><li><p><strong>two</strong><br>more</p></li><li><p></p></li></ul>"
        let numbers = "<ol><li><p>first</p></li><li><p>second</p></li></ol>"
        let html = "<p>intro</p>\(bullets)\(numbers)<ul><li><p>adjacent</p></li></ul><p>outro</p>"
        let session = try EditorKit.session(html)
        EditorKit.type(" more", at: EditorKit.location(of: "intro", in: session) + 5, in: session)
        let saved = try #require(session.takeSave())
        #expect(saved == "<p>intro more</p>\(bullets)\(numbers)<ul><li><p>adjacent</p></li></ul><p>outro</p>")
    }

    // MARK: A long note

    @Test func aFiveThousandParagraphNoteLoadsAndConvertsQuickly() throws {
        let html = (1...5000).map { "<p>Paragraph \($0) of a long note.</p>" }.joined()
        let clock = ContinuousClock()
        var session: EditorSession?
        let load = try clock.measure { session = try EditorKit.session(html) }
        let opened = try #require(session)
        let typing = clock.measure {
            EditorKit.type("!", at: opened.engine.string.length, in: opened)
            _ = opened.isChanged
        }
        #expect(opened.isChanged)
        #expect(load < .seconds(2), "load took \(load)")
        #expect(typing < .seconds(1), "one keystroke and a change test took \(typing)")
    }
}

@Suite("Editor: snapshots")
struct EditorSnapshotTests {
    @Test func aSnapshotWithoutMarkedTextIsTheStateBeforeComposing() throws {
        let session = try EditorKit.session("<h2>ab</h2>")
        let before = session.engine.snapshot().text
        EditorKit.type("\u{304B}", at: 1, in: session)
        let snapshot = session.engine.snapshot(excluding: NSRange(location: 1, length: 1))
        #expect(snapshot.text.isEqual(to: before))
        session.engine.restore(snapshot)
        session.contentDidChange()
        #expect(!session.isChanged)
    }
}
