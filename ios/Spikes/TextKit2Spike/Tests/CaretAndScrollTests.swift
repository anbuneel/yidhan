import SpikeModel
import UIKit
import XCTest
@testable import TextKit2Spike

@MainActor
final class CaretAndScrollTests: XCTestCase {
    var h: Harness!

    override func tearDown() async throws {
        await MainActor.run { h?.tearDown(); h = nil }
    }

    // MARK: Hard breaks

    func testHardBreakInsideAListItem() {
        h = Harness(Samples.named("bulletList")!.html)
        h.setCaret(3)
        let lineOne = h.caretRect(at: 3)
        let itemStart = h.caretRect(at: 0)
        h.editor.insertHardBreak()
        h.settle()
        XCTAssertEqual(h.caret, 4)
        // The caret right after a trailing line separator: a known TextKit 2 weak spot.
        let afterBreak = h.caretRect(at: 4)
        print("OBSERVED caret after trailing hard break: \(afterBreak), line one \(lineOne), item start \(itemStart)")
        XCTAssertGreaterThan(afterBreak.minY, lineOne.minY + 5, "caret did not move to the new line")
        XCTAssertEqual(afterBreak.minX, itemStart.minX, accuracy: 2, "caret not at the item's text start")
        h.type("x")
        XCTAssertEqual(h.html, "<ul><li><p>One<br>x</p></li><li><p>Two</p></li><li><p>Three</p></li></ul><p></p>")
        XCTAssertEqual(h.markers().count, 3, "a hard break must not make a new item")
        let afterX = h.caretRect(at: 5)
        XCTAssertEqual(afterX.minY, afterBreak.minY, accuracy: 1)
        XCTAssertGreaterThan(afterX.minX, afterBreak.minX)
    }

    func testCaretMovesThroughALoadedHardBreak() {
        h = Harness(Samples.named("listHardBreak")!.html) // "Item with\u{2028}a hard break\n..."
        let before = h.caretRect(at: 9)  // end of "Item with"
        let after = h.caretRect(at: 10)  // start of "a hard break"
        XCTAssertGreaterThan(after.minY, before.minY + 5)
        h.setCaret(10)
        h.backspace() // deletes the hard break only
        XCTAssertEqual(h.html, "<ul><li><p>Item witha hard break</p></li><li><p><strong>Bold</strong> item</p></li></ul><p></p>")
    }

    // MARK: Selection

    func testSelectionAcrossAListBoundary() {
        h = Harness("<p>alpha</p><ul><li><p>beta</p></li></ul><p></p>")
        h.select(2, 6) // "pha\nbe"
        let rects = h.tv.selectionRects(for: h.tv.selectedTextRange!).filter { $0.rect.width > 0 }
        let lines = Set(rects.map { Int($0.rect.minY.rounded()) })
        XCTAssertGreaterThanOrEqual(lines.count, 2, "selection should cover both lines")
        h.type("X")
        XCTAssertEqual(h.html, "<p>alXta</p><p></p>")
        XCTAssertEqual(h.caret, 3)
        XCTAssertEqual(h.markers().count, 0)
    }

    func testSelectionFromAListIntoAParagraphKeepsTheItem() {
        h = Harness("<ul><li><p>beta</p></li></ul><p>gamma</p>")
        h.select(2, 5) // "ta\nga"
        h.backspace()
        XCTAssertEqual(h.html, "<ul><li><p>bemma</p></li></ul><p></p>")
    }

    func testSelectAllAndTypeReplacesEverything() {
        h = Harness(Samples.named("orderedList")!.html)
        h.tv.selectAll(nil)
        h.settle()
        h.type("z")
        // The spike keeps the first block's type. Whether Tiptap does the same is for 167-4.
        XCTAssertEqual(h.html, "<ol><li><p>z</p></li></ol><p></p>")
    }

    /// UIKit's own deletion of a paragraph break, with smart insert/delete on (the default).
    func testSystemJoinWithSmartInsertDelete() {
        h = Harness("<p>a</p><p>b</p>")
        h.setCaret(2)
        h.tv.deleteBackward() // straight to UIKit, no delegate: what the system does alone
        h.settle()
        let withSmart = h.html
        h.tearDown()
        h = Harness("<p>a</p><p>b</p>")
        h.tv.smartInsertDeleteType = .no
        h.setCaret(2)
        h.tv.deleteBackward()
        h.settle()
        print("OBSERVED system join: smart insert/delete on \(withSmart), off \(h.html)")
        XCTAssertEqual(h.html, "<p>ab</p>")
    }

    // MARK: Scrolling

    /// Plain UIKit: scrollRangeToVisible to the end of a long document.
    func testScrollRangeToVisibleAtTheEndOfALongDocument() {
        h = Harness(Samples.long.html, height: 500)
        let estimated = h.tv.contentSize.height
        let end = h.tv.textStorage.length
        h.setCaret(end)
        h.tv.scrollRangeToVisible(NSRange(location: end, length: 0))
        h.settle()
        let visible = h.caretIsVisible()
        print("OBSERVED scrollRangeToVisible: caret visible \(visible); contentSize \(estimated) -> \(h.tv.contentSize.height); offset \(h.tv.contentOffset.y); caret y \(h.caretRect(at: end).minY)")
        // Recorded, not asserted: this is the TextKit 2 behaviour the workaround exists for.
    }

    /// The spike's workaround: lay out the caret's paragraph, then scroll to its real rect.
    func testCaretAtTheEndOfALongDocumentIsVisibleWithTheWorkaround() {
        h = Harness(Samples.long.html, height: 500)
        let end = h.tv.textStorage.length
        h.setCaret(end)
        h.editor.scrollCaretIntoView()
        h.settle()
        XCTAssertTrue(h.caretIsVisible(), "caret \(h.caretRect(at: end)) not in \(h.tv.contentOffset) + \(h.tv.bounds.size)")
    }

    /// Cheaper variant: lay out only the caret's paragraph, positions above stay estimated.
    func testCaretAtTheEndWithCaretOnlyLayout() {
        h = Harness(Samples.long.html, height: 500)
        h.editor.layoutFromDocumentStart = false
        let end = h.tv.textStorage.length
        h.setCaret(end)
        h.editor.scrollCaretIntoView()
        h.settle()
        print("OBSERVED caret-only layout: caret visible \(h.caretIsVisible())")
    }

    func testCaretInTheMiddleOfALongDocumentIsVisibleWithTheWorkaround() {
        h = Harness(Samples.long.html, height: 500)
        let mid = (h.tv.textStorage.string as NSString).range(of: "Section 23").location
        h.setCaret(mid)
        h.editor.scrollCaretIntoView()
        print("OBSERVED whole-document layout took \(h.editor.lastLayoutMilliseconds) ms for the long sample (\(h.tv.textStorage.length) UTF-16 units)")
        h.settle()
        XCTAssertTrue(h.caretIsVisible())
    }

    func testTypingAtTheEndOfALongDocumentKeepsTheCaretVisible() {
        h = Harness(Samples.long.html, height: 500)
        let end = h.tv.textStorage.length
        h.setCaret(end)
        h.editor.scrollCaretIntoView()
        h.settle()
        var misses: [Int] = []
        for i in 0..<15 {
            h.type(" more words")
            if !h.caretIsVisible() { misses.append(i) }
            h.pressReturn()
            if !h.caretIsVisible() { misses.append(100 + i) }
        }
        XCTAssertEqual(misses, [], "caret left the visible area after these steps")
        XCTAssertTrue(h.html.hasSuffix("<p> more words</p><p></p>"))
    }

    func testScrollingToTheTopAndBackKeepsTheCaret() {
        h = Harness(Samples.long.html, height: 500)
        let end = h.tv.textStorage.length
        h.setCaret(end)
        h.tv.setContentOffset(.zero, animated: false)
        h.settle()
        h.editor.scrollCaretIntoView()
        h.settle()
        XCTAssertEqual(h.caret, end)
        XCTAssertTrue(h.caretIsVisible())
    }

    // MARK: Undo

    func testUndoAfterListOperationsRestoresTextAndStructure() {
        h = Harness(Samples.named("bulletList")!.html)
        let original = h.html
        h.setCaret(13)
        h.pressReturn()
        let withEmptyItem = h.html
        XCTAssertEqual(withEmptyItem, "<ul><li><p>One</p></li><li><p>Two</p></li><li><p>Three</p></li><li><p></p></li></ul><p></p>")
        h.pressReturn()
        XCTAssertEqual(h.html, "<ul><li><p>One</p></li><li><p>Two</p></li><li><p>Three</p></li></ul><p></p><p></p>")
        h.undo()
        XCTAssertEqual(h.html, withEmptyItem)
        XCTAssertEqual(h.markers().count, 4)
        XCTAssertEqual(h.caret, 14)
        h.undo()
        XCTAssertEqual(h.html, original)
        XCTAssertEqual(h.markers().count, 3)
        XCTAssertFalse(h.editor.isChanged)
        h.redo()
        XCTAssertEqual(h.html, withEmptyItem)
    }

    func testUndoMixesTypingAndListOperations() {
        h = Harness(Samples.named("bulletList")!.html)
        h.setCaret(13)
        h.pressReturn()
        h.type("Four")
        h.setCaret(4)
        h.backspace() // lift "Two"
        XCTAssertEqual(h.html, "<ul><li><p>One</p></li></ul><p>Two</p><ul><li><p>Three</p></li><li><p>Four</p></li></ul><p></p>")
        h.undo()
        XCTAssertEqual(h.html, "<ul><li><p>One</p></li><li><p>Two</p></li><li><p>Three</p></li><li><p>Four</p></li></ul><p></p>")
        h.undo()
        print("OBSERVED after second undo: \(h.html)")
        XCTAssertFalse(h.html.contains("Four"), "typing should undo before the Return")
        h.undo()
        XCTAssertEqual(h.html, Samples.named("bulletList")!.html)
    }

    func testUndoAfterShiftTabAndBold() {
        h = Harness(Samples.named("orderedList")!.html)
        h.setCaret(8)
        h.tv.handleShiftTab()
        h.settle()
        h.select(0, 5)
        h.editor.toggleMark(.spikeBold)
        h.settle()
        h.undo()
        XCTAssertEqual(h.html, "<ol><li><p>First</p></li></ol><p>Second</p><ol><li><p>Third</p></li></ol><p></p>")
        h.undo()
        XCTAssertEqual(h.html, Samples.named("orderedList")!.html)
        XCTAssertEqual(h.markers(), ["1.", "2.", "3."])
    }
}
