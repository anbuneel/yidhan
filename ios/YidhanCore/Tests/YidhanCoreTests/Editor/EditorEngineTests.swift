import Foundation
import Testing
@testable import YidhanCore

@Suite("Editor: conversion")
struct EditorTextTests {
    @Test func theTextViewHoldsParagraphsSeparatedByNewlinesAndBreaksAsLineSeparators() throws {
        let session = try EditorKit.session("<h1>T</h1><p>a<br>b</p><ul><li><p>i</p></li><li><p>j</p></li></ul><p></p>")
        #expect(session.engine.string as String == "T\na\u{2028}b\ni\nj\n")
        #expect(session.engine.lastBlock == .paragraph)
    }

    @Test func blockKindsAreReadFromEachParagraphsNewline() throws {
        let session = try EditorKit.session("<h2>T</h2><ol><li><p>i</p></li></ol><ul><li><p>j</p></li></ul><p>end</p>")
        let kinds = EditorText.paragraphs(in: session.engine.string).map(session.engine.blockKind(of:))
        #expect(kinds == [.heading(.two), .orderedItem(list: 1), .bulletItem(list: 2), .paragraph])
    }

    @Test func adjacentListsStayApart() throws {
        let html = "<ul><li><p>a</p></li></ul><ul><li><p>b</p></li></ul><p></p>"
        let session = try EditorKit.session(html)
        EditorKit.type("x", at: 0, in: session)
        #expect(EditorKit.html(session) == "<ul><li><p>xa</p></li></ul><ul><li><p>b</p></li></ul><p></p>")
    }

    @Test func aHardBreakInsideBoldCarriesBoldBothWays() throws {
        let session = try EditorKit.session("<p><strong>a<br>b</strong></p>")
        #expect(EditorText.marks(at: 1, in: session.engine.storage) == .bold)
        #expect(session.document.blocks == [.paragraph([.text("a", .bold), .hardBreak(.bold), .text("b", .bold)])])
    }

    /// The 167-2 decision left to this session: a loaded double space shows as stored.
    @Test func aLoadedDoubleSpaceShowsAsTwoSpaces() throws {
        let session = try EditorKit.session("<p>a  b</p>")
        #expect(session.engine.string as String == "a  b")
        EditorKit.type("c", at: 4, in: session)
        #expect(EditorKit.saved(session) == "<p>a &nbsp;bc</p>")
    }

    @Test func anEmptyNoteAndOneEmptyParagraphStayDistinct() throws {
        let empty = try EditorKit.session("")
        let paragraph = try EditorKit.session("<p></p>")
        #expect(empty.engine.string.length == 0 && paragraph.engine.string.length == 0)
        #expect(empty.document.blocks.isEmpty)
        #expect(paragraph.document.blocks == [.paragraph([])])
        #expect(EditorKit.saved(empty) == "<p></p>")
    }

    @Test func typingIntoAnEmptyNoteAndDeletingItAgainIsUnchanged() throws {
        let session = try EditorKit.session("")
        EditorKit.type("a", at: 0, in: session)
        #expect(EditorKit.html(session) == "<p>a</p>")
        EditorKit.deleteBackward(at: 1, in: session)
        #expect(!session.isChanged)
    }
}

@Suite("Editor: editing")
struct EditorEngineTests {
    @Test func typingAndDeletingInAParagraphAndAHeading() throws {
        let session = try EditorKit.session("<h2>Head</h2><p>Body</p>")
        EditorKit.type("er", at: 4, in: session)
        EditorKit.type("y", at: session.engine.string.length, in: session)
        #expect(EditorKit.html(session) == "<h2>Header</h2><p>Bodyy</p>")
        EditorKit.deleteBackward(at: 6, in: session)
        #expect(EditorKit.html(session) == "<h2>Heade</h2><p>Bodyy</p>")
    }

    @Test func returnInTheMiddleOfAParagraphSplitsIt() throws {
        let session = try EditorKit.session("<p>abcd</p>")
        let caret = session.engine.insertParagraphBreak(replacing: NSRange(location: 2, length: 0))
        session.contentDidChange()
        #expect(caret == 3)
        #expect(EditorKit.html(session) == "<p>ab</p><p>cd</p>")
    }

    @Test func returnAtTheEndOfAHeadingStartsAParagraph() throws {
        let session = try EditorKit.session("<h1>Title</h1>")
        let caret = session.engine.insertParagraphBreak(replacing: NSRange(location: 5, length: 0))
        EditorKit.type("x", at: caret, in: session)
        #expect(EditorKit.html(session) == "<h1>Title</h1><p>x</p>")
    }

    @Test func returnInTheMiddleOfAHeadingMakesTwoHeadings() throws {
        let session = try EditorKit.session("<h3>TitleTwo</h3><p></p>")
        session.engine.insertParagraphBreak(replacing: NSRange(location: 5, length: 0))
        session.contentDidChange()
        #expect(EditorKit.html(session) == "<h3>Title</h3><h3>Two</h3><p></p>")
    }

    @Test func returnOverASelectionReplacesIt() throws {
        let session = try EditorKit.session("<p>abcdef</p>")
        session.engine.insertParagraphBreak(replacing: NSRange(location: 2, length: 2))
        session.contentDidChange()
        #expect(EditorKit.html(session) == "<p>ab</p><p>ef</p>")
    }

    /// Tiptap's `splitBlock` keeps bold and italic for the next typed text. So does
    /// this, until the caret moves.
    @Test func returnAtTheEndOfBoldKeepsBoldForTypingUntilTheCaretMoves() throws {
        let session = try EditorKit.session("<p><strong>bold</strong></p>")
        let caret = session.engine.insertParagraphBreak(replacing: NSRange(location: 4, length: 0))
        #expect(session.engine.typingState(at: NSRange(location: caret, length: 0)).marks == .bold)
        EditorKit.type("x", at: caret, in: session)
        #expect(EditorKit.html(session) == "<p><strong>bold</strong></p><p><strong>x</strong></p>")

        let other = try EditorKit.session("<p><strong>bold</strong></p>")
        let next = other.engine.insertParagraphBreak(replacing: NSRange(location: 4, length: 0))
        other.engine.clearPendingMarks(unlessAt: 0)
        #expect(other.engine.typingState(at: NSRange(location: next, length: 0)).marks == [])
    }

    /// Tiptap's `setHardBreak` inserts the break with no mark, and keeps the marks at the
    /// caret for the next typed text (`linkEdit/hardBreakInBoldThenType` in the corpus).
    @Test func aHardBreakCarriesNoMarkAndKeepsTheCaretsMarks() throws {
        let session = try EditorKit.session("<p><strong>ab</strong>c</p>")
        let caret = session.engine.insertHardBreak(replacing: NSRange(location: 1, length: 0))
        session.contentDidChange()
        #expect(caret == 2)
        #expect(EditorKit.html(session) == "<p><strong>a</strong><br><strong>b</strong>c</p>")
        #expect(session.engine.typingState(at: NSRange(location: caret, length: 0)).marks == .bold)
    }

    @Test func aHardBreakInAHeading() throws {
        let session = try EditorKit.session("<h2>ab</h2>")
        session.engine.insertHardBreak(replacing: NSRange(location: 1, length: 0))
        session.contentDidChange()
        #expect(EditorKit.saved(session) == "<h2>a<br>b</h2><p></p>")
    }

    @Test(arguments: [
        (EditorBlockKind.heading(.one), "<h1>text</h1>"),
        (.heading(.two), "<h2>text</h2>"),
        (.heading(.three), "<h3>text</h3>"),
    ])
    func aParagraphBecomesAHeading(kind: EditorBlockKind, expected: String) throws {
        let session = try EditorKit.session("<p>text</p>")
        session.engine.setTextBlock(kind, for: NSRange(location: 2, length: 0))
        session.contentDidChange()
        #expect(EditorKit.html(session) == expected)
    }

    @Test func aHeadingBecomesAParagraphAndKeepsItsMarks() throws {
        let session = try EditorKit.session("<h1>a <em>b</em></h1>")
        session.engine.setTextBlock(.paragraph, for: NSRange(location: 0, length: 0))
        session.contentDidChange()
        #expect(EditorKit.html(session) == "<p>a <em>b</em></p>")
    }

    @Test func boldOnASelectionAddsThenRemoves() throws {
        let session = try EditorKit.session("<p>abcd</p>")
        let range = NSRange(location: 1, length: 2)
        session.engine.toggleMark(.bold, at: range)
        session.contentDidChange()
        #expect(EditorKit.html(session) == "<p>a<strong>bc</strong>d</p>")
        session.engine.toggleMark(.bold, at: range)
        session.contentDidChange()
        #expect(EditorKit.html(session) == "<p>abcd</p>")
        #expect(!session.isChanged)
    }

    @Test func boldOnAPartlyBoldSelectionMakesItAllBold() throws {
        let session = try EditorKit.session("<p>a<strong>b</strong>c</p>")
        session.engine.toggleMark(.bold, at: NSRange(location: 0, length: 3))
        session.contentDidChange()
        #expect(EditorKit.html(session) == "<p><strong>abc</strong></p>")
    }

    @Test func italicInsideBoldNests() throws {
        let session = try EditorKit.session("<p><strong>abc</strong></p>")
        session.engine.toggleMark(.italic, at: NSRange(location: 1, length: 1))
        session.contentDidChange()
        #expect(EditorKit.html(session) == "<p><strong>a<em>b</em>c</strong></p>")
    }

    @Test func boldOnASelectionMarksTheHardBreakInside() throws {
        let session = try EditorKit.session("<p>a<br>b</p>")
        session.engine.toggleMark(.bold, at: NSRange(location: 0, length: 3))
        session.contentDidChange()
        #expect(EditorKit.html(session) == "<p><strong>a<br>b</strong></p>")
    }

    @Test func boldWithACaretAppliesToTheNextTypedText() throws {
        let session = try EditorKit.session("<p>ab</p>")
        session.engine.toggleMark(.bold, at: NSRange(location: 1, length: 0))
        EditorKit.type("X", at: 1, in: session)
        EditorKit.type("Y", at: 2, in: session)
        #expect(EditorKit.html(session) == "<p>a<strong>XY</strong>b</p>")
    }

    @Test func boldOffWithACaretInsideBoldTypesPlain() throws {
        let session = try EditorKit.session("<p><strong>ab</strong></p>")
        session.engine.toggleMark(.bold, at: NSRange(location: 1, length: 0))
        EditorKit.type("x", at: 1, in: session)
        #expect(EditorKit.html(session) == "<p><strong>a</strong>x<strong>b</strong></p>")
    }

    @Test func atTheStartOfAParagraphTypingTakesTheFirstCharactersMarks() throws {
        let session = try EditorKit.session("<p>x</p><p><em>lean</em></p>")
        let start = EditorKit.location(of: "lean", in: session)
        EditorKit.type("o", at: start, in: session)
        #expect(EditorKit.html(session) == "<p>x</p><p><em>olean</em></p>")
    }

    @Test func aReplacementAcrossParagraphsKeepsTheFirstParagraphsKind() throws {
        let session = try EditorKit.session("<h2>head</h2><p>body</p><ul><li><p>item</p></li></ul><p></p>")
        let start = 2
        let end = EditorKit.location(of: "dy", in: session)
        session.engine.replace(NSRange(location: start, length: end - start), with: "-", marks: [])
        session.contentDidChange()
        #expect(EditorKit.html(session) == "<h2>he-dy</h2><ul><li><p>item</p></li></ul><p></p>")
    }

    @Test func deletingIntoTheLastParagraphGivesItTheFirstKind() throws {
        let session = try EditorKit.session("<p>ab</p><h1>cd</h1>")
        session.engine.replace(NSRange(location: 1, length: 3), with: "", marks: [])
        session.contentDidChange()
        #expect(EditorKit.html(session) == "<p>ad</p>")
        #expect(session.engine.lastBlock == .paragraph)
    }

    // MARK: An empty last block keeps its kind

    @Test func emptyingTheLastHeadingKeepsAnEmptyHeading() throws {
        let session = try EditorKit.session("<p>a</p><h1>b</h1>")
        EditorKit.deleteBackward(at: 3, in: session)
        #expect(EditorKit.html(session) == "<p>a</p><h1></h1>")
        #expect(EditorKit.saved(session) == "<p>a</p><h1></h1><p></p>")
        // Typing into it types a heading.
        EditorKit.type("c", at: 2, in: session)
        #expect(EditorKit.html(session) == "<p>a</p><h1>c</h1>")
    }

    @Test func aLoadedEmptyLastListItemKeepsItsKind() throws {
        let html = "<ul><li><p>a</p></li><li><p></p></li></ul>"
        let session = try EditorKit.session(html)
        #expect(session.engine.lastBlock == .bulletItem(list: 1))
        EditorKit.type("b", at: 2, in: session)
        #expect(EditorKit.html(session) == "<ul><li><p>a</p></li><li><p>b</p></li></ul>")
    }

    @Test func aHeadingCommandOnAnEmptyLastParagraph() throws {
        let session = try EditorKit.session("<p>a</p><p></p>")
        session.engine.setTextBlock(.heading(.two), for: NSRange(location: 2, length: 0))
        session.contentDidChange()
        #expect(EditorKit.html(session) == "<p>a</p><h2></h2>")
        #expect(session.engine.typingState(at: NSRange(location: 2, length: 0)).block == .heading(.two))
    }

    // MARK: Lists at the engine's lowest level (the list keys are in EditorListTests)

    @Test func typingInsideAListItem() throws {
        let session = try EditorKit.session("<ol><li><p>one</p></li><li><p>two</p></li></ol><p></p>")
        EditorKit.type("!", at: 3, in: session)
        #expect(EditorKit.html(session) == "<ol><li><p>one!</p></li><li><p>two</p></li></ol><p></p>")
    }

    /// Return at the end of a non-empty item makes a new item in the same list. Return on
    /// an empty item leaves the list; `EditorListTests` and the corpus cover that.
    @Test func returnInAListItemMakesANewItemInTheSameList() throws {
        let session = try EditorKit.session("<ul><li><p>onetwo</p></li></ul><p></p>")
        let caret = session.engine.insertParagraphBreak(replacing: NSRange(location: 3, length: 0))
        session.engine.insertParagraphBreak(replacing: NSRange(location: caret - 1, length: 0))
        session.contentDidChange()
        #expect(EditorKit.html(session) == "<ul><li><p>one</p></li><li><p></p></li><li><p>two</p></li></ul><p></p>")
    }

    /// A raw delete of the boundary before an item, through `replace`, joins the item to
    /// the block before it, which keeps its own kind. Backspace does not come here: it goes
    /// through `press(.deleteBackward)`, which lifts the item as ProseMirror does.
    @Test func deletingTheBoundaryBeforeAnItemJoinsItToThePreviousBlock() throws {
        let session = try EditorKit.session("<p>intro</p><ul><li><p>item</p></li><li><p>next</p></li></ul><p></p>")
        let item = EditorKit.location(of: "item", in: session)
        session.engine.replace(NSRange(location: item - 1, length: 1), with: "", marks: [])
        session.contentDidChange()
        #expect(EditorKit.html(session) == "<p>introitem</p><ul><li><p>next</p></li></ul><p></p>")
    }

    @Test func aMarkInsideAListItem() throws {
        let session = try EditorKit.session("<ul><li><p>abc</p></li></ul><p></p>")
        session.engine.toggleMark(.italic, at: NSRange(location: 0, length: 3))
        session.contentDidChange()
        #expect(EditorKit.html(session) == "<ul><li><p><em>abc</em></p></li></ul><p></p>")
    }

    // MARK: Normalize

    @Test func normalizeMakesAParagraphOneKindAndIsIdempotent() throws {
        let session = try EditorKit.session("<h1>ab</h1><p>c</p>")
        let storage = session.engine.storage
        // A stray kind on one character, as a stale typing attribute could leave.
        storage.addAttribute(.yidhanBlock, value: "p", range: NSRange(location: 1, length: 1))
        storage.addAttribute(.yidhanMarks, value: NSNumber(value: EditableMarks.bold.rawValue), range: NSRange(location: 2, length: 1))
        session.engine.normalize(NSRange(location: 1, length: 0))
        let once = session.engine.snapshot().text
        session.engine.normalize(NSRange(location: 0, length: storage.length))
        #expect(storage.isEqual(to: once))
        session.contentDidChange()
        #expect(EditorKit.html(session) == "<h1>ab</h1><p>c</p>")
    }

    @Test func blockKindsRoundTripThroughTheirAttributeValue() {
        let kinds: [EditorBlockKind] = [.paragraph, .heading(.one), .heading(.two), .heading(.three), .bulletItem(list: 3), .orderedItem(list: 12)]
        for kind in kinds {
            #expect(EditorBlockKind(attributeValue: kind.attributeValue) == kind)
        }
        #expect(EditorBlockKind(attributeValue: "h4") == nil)
        #expect(EditorBlockKind(attributeValue: "ul x") == nil)
    }

    // MARK: Saving

    @Test func aSaveBecomesTheNewBaseline() throws {
        let session = try EditorKit.session("<h2>a</h2>")
        EditorKit.type(" ", at: 1, in: session)
        let saved = try #require(session.takeSave())
        #expect(saved == "<h2>a&nbsp;</h2><p></p>")
        #expect(!session.isChanged)
        #expect(session.takeSave() == nil)
        EditorKit.type("b", at: 2, in: session)
        #expect(session.isChanged)
    }
}

/// The renderer fixture the editor gallery compares read and edited.
@Test func theEditableSubsetFixtureOpensEditable() throws {
    let session = try EditorKit.session(try Fixture.html("editable-subset"))
    #expect(!session.isChanged)
}
