import Foundation
import Testing
@testable import YidhanCore

/// Underline, strike, inline code and highlight in the editor (171-1). The corpus replays
/// the web's own results (`mark/*` cases); these pin the engine's rules one at a time.
@Suite("Editor: marks")
struct EditorMarkTests {
    @Test func codeReplacesEveryOtherMarkAndTakesNoMore() {
        let all: EditableMarks = [.bold, .italic, .underline, .strike, .highlight]
        #expect(all.adding(.code) == .code)
        #expect(EditableMarks.code.adding(.bold) == .code)
        #expect(EditableMarks.code.adding(.highlight) == .code)
        #expect(EditableMarks.bold.adding(.underline) == [.bold, .underline])
    }

    @Test func eachMarkOnASelectionAddsThenRemoves() throws {
        for (mark, tag) in [(EditableMarks.underline, "u"), (.strike, "s"), (.code, "code"), (.highlight, "mark")] {
            let session = try EditorKit.session("<p>abcd</p>")
            let range = NSRange(location: 1, length: 2)
            session.engine.toggleMark(mark, at: range)
            session.contentDidChange()
            #expect(EditorKit.html(session) == "<p>a<\(tag)>bc</\(tag)>d</p>")
            session.engine.toggleMark(mark, at: range)
            session.contentDidChange()
            #expect(EditorKit.html(session) == "<p>abcd</p>")
            #expect(!session.isChanged)
        }
    }

    @Test func codeOverMarkedTextDropsTheOtherMarks() throws {
        let session = try EditorKit.session("<p><strong><em><u>abc</u></em></strong></p>")
        session.engine.toggleMark(.code, at: NSRange(location: 0, length: 3))
        session.contentDidChange()
        #expect(EditorKit.html(session) == "<p><code>abc</code></p>")
    }

    @Test func boldOverCodeAloneChangesNothing() throws {
        let session = try EditorKit.session("<p>a<code>bc</code>d</p>")
        session.engine.toggleMark(.bold, at: NSRange(location: 1, length: 2))
        session.contentDidChange()
        #expect(EditorKit.html(session) == "<p>a<code>bc</code>d</p>")
        #expect(!session.isChanged)
    }

    @Test func aMarkIsActiveOverASelectionOnlyWhenEveryCharacterHasIt() throws {
        let session = try EditorKit.session("<p>a<u>bc</u>d</p>")
        #expect(session.engine.rangeHasMark(.underline, in: NSRange(location: 1, length: 2)))
        #expect(!session.engine.rangeHasMark(.underline, in: NSRange(location: 0, length: 3)))
        #expect(!session.engine.rangeHasMark(.strike, in: NSRange(location: 1, length: 2)))
    }

    @Test func typingOverASelectionTakesItsFirstCharactersMarks() throws {
        let session = try EditorKit.session("<p>a<u>bc</u>d</p><p>e</p>")
        let engine = session.engine
        #expect(engine.typingMarks(replacing: NSRange(location: 1, length: 2)) == .underline)
        #expect(engine.typingMarks(replacing: NSRange(location: 0, length: 2)) == [])
        // From the end of a paragraph into the next: none, as ProseMirror's
        // `marksAcross` is null there.
        #expect(engine.marksAcross(NSRange(location: 4, length: 2)) == nil)
        #expect(engine.typingMarks(replacing: NSRange(location: 4, length: 2)) == [])
    }

    @Test func deletingAMarkedSelectionKeepsTheMarkUntilTheCaretMoves() throws {
        let session = try EditorKit.session("<p>a<mark>bc</mark>d</p>")
        let engine = session.engine
        let selection = NSRange(location: 1, length: 2)
        engine.keepMarksOfDeletedSelection(selection)
        engine.storage.deleteCharacters(in: selection)
        engine.normalize(NSRange(location: 1, length: 0))
        #expect(engine.typingState(at: NSRange(location: 1, length: 0)).marks == .highlight)
        engine.clearPendingMarks(unlessAt: 2)
        #expect(engine.typingState(at: NSRange(location: 1, length: 0)).marks == [])
    }

    @Test func arrowRightLeavesCodeOnlyAtTheEndOfItsParagraph() throws {
        let session = try EditorKit.session("<p>a<code>bc</code></p><p><code>x</code>y</p><p></p>")
        let engine = session.engine
        #expect(engine.exitCode(at: NSRange(location: 2, length: 0)) == nil)
        #expect(engine.exitCode(at: NSRange(location: 1, length: 2)) == nil)
        #expect(engine.exitCode(at: NSRange(location: 6, length: 0)) == nil)
        #expect(engine.exitCode(at: NSRange(location: 7, length: 0)) == nil)
        #expect(engine.exitCode(at: NSRange(location: 5, length: 0)) == nil)
        #expect(engine.exitCode(at: NSRange(location: 3, length: 0)) == 4)
        session.contentDidChange()
        EditorKit.type("x", at: 4, in: session)
        #expect(EditorKit.html(session) == "<p>a<code>bc</code> x</p><p><code>x</code>y</p><p></p>")
    }

    @Test func smartTypographyNeverRunsInOrBesideCode() throws {
        let session = try EditorKit.session("<p>a<code>bc</code></p><p><code>d</code></p>")
        let engine = session.engine
        #expect(engine.smartTypographyMatch(typing: "\"", over: NSRange(location: 2, length: 0)) == nil)
        #expect(engine.smartTypographyMatch(typing: "\"", over: NSRange(location: 3, length: 0)) == nil)
        #expect(engine.smartTypographyMatch(typing: "\"", over: NSRange(location: 4, length: 0)) == nil)
        #expect(engine.smartTypographyMatch(typing: "\"", over: NSRange(location: 1, length: 0)) != nil)
    }

    @Test func aMarkChosenAtACaretTypesThenStopsAtTheNextCaretMove() throws {
        let session = try EditorKit.session("<p>ab</p>")
        session.engine.toggleMark(.strike, at: NSRange(location: 1, length: 0))
        EditorKit.type("x", at: 1, in: session)
        session.engine.clearPendingMarks(unlessAt: 0)
        EditorKit.type("y", at: 0, in: session)
        #expect(EditorKit.html(session) == "<p>ya<s>x</s>b</p>")
    }
}
