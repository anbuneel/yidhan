import SpikeModel
import UIKit
import XCTest
@testable import TextKit2Spike

@MainActor
final class RoundTripInTextViewTests: XCTestCase {
    var h: Harness!

    override func tearDown() async throws {
        await MainActor.run { h?.tearDown(); h = nil }
    }

    /// Load into a live TextKit 2 text view, do nothing that edits, read back: same bytes.
    func testEveryEditableSampleComesBackByteIdenticalAfterNoOps() {
        for sample in Samples.editable + [Samples.long] {
            h = Harness(sample.html)
            XCTAssertNil(h.editor.notEditableReason, sample.id)
            XCTAssertEqual(h.bytes, Array(sample.html.utf8), "\(sample.id) on load")
            // No-ops: focus, move the caret, select all, deselect, scroll.
            let length = h.tv.textStorage.length
            for loc in stride(from: 0, through: length, by: max(1, length / 7)) { h.setCaret(loc) }
            h.tv.selectAll(nil)
            h.settle()
            h.setCaret(0)
            h.tv.setContentOffset(CGPoint(x: 0, y: max(0, h.tv.contentSize.height - h.tv.bounds.height)), animated: false)
            h.settle()
            h.tv.resignFirstResponder()
            h.tv.becomeFirstResponder()
            h.settle()
            XCTAssertFalse(h.editor.isChanged, "\(sample.id) marked changed by a no-op")
            XCTAssertEqual(h.bytes, Array(sample.html.utf8), "\(sample.id) after no-ops")
            h.tearDown()
            h = nil
        }
    }

    func testNotEditableSamplesOpenReadOnlyAndKeepTheirBytes() {
        for sample in Samples.notEditable {
            h = Harness(sample.html)
            XCTAssertNotNil(h.editor.notEditableReason, sample.id)
            XCTAssertFalse(h.tv.isEditable, sample.id)
            h.tv.insertText("x")
            h.tv.deleteBackward()
            h.editor.setBlockType("ul")
            h.editor.insertHardBreak()
            h.settle()
            XCTAssertEqual(h.bytes, Array(sample.html.utf8), "\(sample.id) changed")
            XCTAssertFalse(h.editor.isChanged, sample.id)
            h.tearDown()
            h = nil
        }
    }

    func testTypingThenDeletingTheSameCharacterIsUnchanged() {
        h = Harness(Samples.named("listHardBreak")!.html)
        h.setCaret(4)
        h.type("q")
        XCTAssertTrue(h.editor.isChanged)
        h.backspace()
        XCTAssertFalse(h.editor.isChanged)
    }

    // MARK: Unicode

    func testUnicodeSurvivesAndTheCaretSteps() {
        let sample = Samples.named("unicode")!
        h = Harness(sample.html)
        XCTAssertEqual(h.bytes, Array(sample.html.utf8))
        let text = h.tv.textStorage.string as NSString
        // Item 1: "café cafe\u{301}" (composed, then decomposed).
        let item1End = text.range(of: "\n").location
        h.setCaret(item1End)
        h.backspace() // removes the decomposed é as one grapheme?
        let afterDecomposed = h.html
        print("OBSERVED backspace after decomposed é: \(afterDecomposed.debugDescription)")
        XCTAssertTrue(afterDecomposed.hasPrefix("<ul><li><p>caf\u{00E9} caf</p></li>"), "decomposed é should go as one character")
        XCTAssertTrue(Array(afterDecomposed.utf8).starts(with: Array("<ul><li><p>caf\u{00E9}".utf8)), "composed é bytes changed")

        // Item 2: thumbs up with a skin-tone modifier, 4 UTF-16 units, one grapheme.
        let t2 = h.tv.textStorage.string as NSString
        let emojiStart = t2.range(of: "\u{1F44D}\u{1F3FD}").location
        XCTAssertNotEqual(emojiStart, NSNotFound)
        h.setCaret(emojiStart + 4)
        XCTAssertEqual(h.caret, emojiStart + 4)
        // One character step from just before the emoji, through the text view's tokenizer.
        let before = h.tv.position(from: h.tv.beginningOfDocument, offset: emojiStart)
        let next = before.flatMap { h.tv.tokenizer.position(from: $0, toBoundary: .character, inDirection: .storage(.forward)) }
        let step = next.map { h.tv.offset(from: h.tv.beginningOfDocument, to: $0) - emojiStart }
        print("OBSERVED one character step over the emoji: +\(String(describing: step)) UTF-16 units")
        XCTAssertEqual(step, 4, "a character step stopped inside the emoji")
        h.backspace()
        XCTAssertTrue(h.html.contains("<li><p> thumbs</p></li>"), "emoji with modifier should delete whole: \(h.html)")

        // Item 3: Hebrew. Type at its end; the bytes before stay.
        let t3 = h.tv.textStorage.string as NSString
        let hebrewEnd = t3.range(of: "\u{05E2}\u{05D5}\u{05DC}\u{05DD}").upperBound
        h.setCaret(hebrewEnd)
        h.type("!")
        XCTAssertTrue(h.html.contains("<li><p>\u{05E9}\u{05DC}\u{05D5}\u{05DD} \u{05E2}\u{05D5}\u{05DC}\u{05DD}!</p></li>"), h.html)
        XCTAssertEqual(h.markers().count, 3)
    }

    func testRightToLeftItemCaretRects() {
        h = Harness("<ul><li><p>\u{05E9}\u{05DC}\u{05D5}\u{05DD}</p></li></ul><p></p>")
        let start = h.caretRect(at: 0)
        let end = h.caretRect(at: 4)
        print("OBSERVED RTL caret start \(start) end \(end)")
        // In an RTL run the logical end sits left of the logical start.
        XCTAssertLessThan(end.minX, start.minX)
    }

    // MARK: Smart punctuation

    func testSmartPunctuationDefaults() {
        h = Harness("<p></p>")
        print("OBSERVED smartQuotesType \(h.tv.smartQuotesType.rawValue) smartDashesType \(h.tv.smartDashesType.rawValue) smartInsertDeleteType \(h.tv.smartInsertDeleteType.rawValue)")
        XCTAssertEqual(h.tv.smartQuotesType, .default)
        XCTAssertEqual(h.tv.smartDashesType, .default)
        // UIKeyInput insertText bypasses the keyboard's substitutions; the UI test types
        // through the keyboard and records what actually happens.
        h.type("\"a\" -- b")
        XCTAssertEqual(h.html, "<p>\"a\" -- b</p>")
    }
}
