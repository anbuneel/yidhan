import SpikeModel
import UIKit
import XCTest
@testable import TextKit2Spike

// Text positions in the samples:
//   bulletList  "One\nTwo\nThree\n"     One 0–3, Two 4–7, Three 8–13, trailing <p> at 14
//   orderedList "First\nSecond\nThird\n" First 0–5, Second 6–12, Third 13–18

@MainActor
final class ListEditingTests: XCTestCase {
    var h: Harness!

    override func tearDown() async throws {
        await MainActor.run { h?.tearDown(); h = nil }
    }

    func load(_ id: String) {
        h = Harness(Samples.named(id)!.html)
    }

    func testRenderedParagraphsShowMarkers() {
        load("orderedList")
        print("RENDERED ordered:", h.renderedParagraphs().map { $0.debugDescription })
        XCTAssertEqual(h.markers(), ["1.", "2.", "3."])
        load("bulletList")
        print("RENDERED bullet:", h.renderedParagraphs().map { $0.debugDescription })
        XCTAssertEqual(h.markers().count, 3)
    }

    func testReturnAtEndOfItemAddsAnItem() {
        load("bulletList")
        h.setCaret(3)
        h.pressReturn()
        XCTAssertEqual(h.html, "<ul><li><p>One</p></li><li><p></p></li><li><p>Two</p></li><li><p>Three</p></li></ul><p></p>")
        XCTAssertEqual(h.caret, 4)
        XCTAssertEqual(h.markers().count, 4)
        h.type("New")
        XCTAssertEqual(h.html, "<ul><li><p>One</p></li><li><p>New</p></li><li><p>Two</p></li><li><p>Three</p></li></ul><p></p>")
        XCTAssertEqual(h.caret, 7)
    }

    func testReturnInsideAnItemSplitsIt() {
        load("bulletList")
        h.setCaret(1)
        h.pressReturn()
        XCTAssertEqual(h.html, "<ul><li><p>O</p></li><li><p>ne</p></li><li><p>Two</p></li><li><p>Three</p></li></ul><p></p>")
        XCTAssertEqual(h.caret, 2)
    }

    func testReturnOnAnEmptyItemLeavesTheList() {
        load("emptyListItem") // "Before\n\nAfter\n"
        h.setCaret(7)
        h.pressReturn()
        XCTAssertEqual(h.html, "<ul><li><p>Before</p></li></ul><p></p><ul><li><p>After</p></li></ul><p></p>")
        XCTAssertEqual(h.caret, 7)
        XCTAssertEqual(h.markers().count, 2)
    }

    func testReturnAtTheEndOfTheLastItemThenReturnTwiceLeavesTheList() {
        load("bulletList")
        h.setCaret(13)
        h.pressReturn()
        XCTAssertEqual(h.caret, 14)
        XCTAssertEqual(h.markers().count, 4, "an empty last item needs a marker")
        h.type("Four")
        XCTAssertEqual(h.html, "<ul><li><p>One</p></li><li><p>Two</p></li><li><p>Three</p></li><li><p>Four</p></li></ul><p></p>")
        h.pressReturn()
        h.pressReturn()
        XCTAssertEqual(h.html, "<ul><li><p>One</p></li><li><p>Two</p></li><li><p>Three</p></li><li><p>Four</p></li></ul><p></p><p></p>")
        XCTAssertEqual(h.caret, 19)
        h.type("after")
        XCTAssertEqual(h.html, "<ul><li><p>One</p></li><li><p>Two</p></li><li><p>Three</p></li><li><p>Four</p></li></ul><p>after</p><p></p>")
    }

    func testTypingInTheTrailingParagraphAfterAListMakesAParagraph() {
        load("bulletList")
        h.setCaret(14)
        h.type("tail")
        XCTAssertEqual(h.html, "<ul><li><p>One</p></li><li><p>Two</p></li><li><p>Three</p></li></ul><p>tail</p>")
        XCTAssertEqual(h.markers().count, 3)
    }

    func testBackspaceAtTheStartOfAnItemLiftsIt() {
        load("bulletList")
        h.setCaret(4)
        h.backspace()
        XCTAssertEqual(h.html, "<ul><li><p>One</p></li></ul><p>Two</p><ul><li><p>Three</p></li></ul><p></p>")
        XCTAssertEqual(h.caret, 4)
    }

    func testBackspaceAtTheStartOfTheDocumentLiftsTheFirstItem() {
        load("bulletList")
        h.setCaret(0)
        h.backspace()
        XCTAssertEqual(h.html, "<p>One</p><ul><li><p>Two</p></li><li><p>Three</p></li></ul><p></p>")
        XCTAssertEqual(h.caret, 0)
    }

    func testBackspaceAtTheStartOfAParagraphAfterAListJoinsTheLastItem() {
        h = Harness("<ul><li><p>a</p></li></ul><p>b</p>")
        h.setCaret(2)
        h.backspace()
        // The joined item ends the document, so the trailing paragraph comes back, as on the web.
        XCTAssertEqual(h.html, "<ul><li><p>ab</p></li></ul><p></p>")
        XCTAssertEqual(h.caret, 1)
    }

    func testBackspaceInsideTextIsPlainDeletion() {
        load("bulletList")
        h.setCaret(7)
        h.backspace()
        XCTAssertEqual(h.html, "<ul><li><p>One</p></li><li><p>Tw</p></li><li><p>Three</p></li></ul><p></p>")
    }

    func testTabDoesNothingAndShiftTabLifts() {
        load("bulletList")
        let before = h.bytes
        h.setCaret(5)
        h.pressTab()
        XCTAssertEqual(h.bytes, before, "Tab must not insert a tab or nest")
        XCTAssertFalse(h.editor.isChanged)
        h.tv.handleShiftTab()
        h.settle()
        XCTAssertEqual(h.html, "<ul><li><p>One</p></li></ul><p>Two</p><ul><li><p>Three</p></li></ul><p></p>")
        XCTAssertEqual(h.caret, 5)
    }

    func testOrderedListRenumbersWhenAnItemIsLifted() {
        load("orderedList")
        h.setCaret(8)
        h.tv.handleShiftTab()
        h.settle()
        XCTAssertEqual(h.html, "<ol><li><p>First</p></li></ol><p>Second</p><ol><li><p>Third</p></li></ol><p></p>")
        XCTAssertEqual(h.markers(), ["1.", "1."])
    }

    func testOrderedListRenumbersWhenAnItemIsDeleted() {
        load("orderedList")
        h.select(6, 7) // "Second\n"
        h.backspace()
        XCTAssertEqual(h.html, "<ol><li><p>First</p></li><li><p>Third</p></li></ol><p></p>")
        XCTAssertEqual(h.markers(), ["1.", "2."])
    }

    func testOrderedListRenumbersWhenAnItemIsAdded() {
        load("orderedList")
        h.setCaret(5)
        h.pressReturn()
        h.type("New")
        XCTAssertEqual(h.markers(), ["1.", "2.", "3.", "4."])
    }

    /// Without re-touching the rest of the list, does TextKit 2 redraw later markers?
    func testRenumberingWithoutTheWholeListRefresh() {
        load("orderedList")
        h.editor.refreshWholeList = false
        h.setCaret(5)
        h.pressReturn()
        let added = h.markers()
        h.select(6, 1)
        h.backspace() // delete the new empty item again
        let deleted = h.markers()
        print("OBSERVED without refresh: after add \(added), after delete \(deleted)")
        XCTAssertEqual(added, ["1.", "2.", "3.", "4."])
        XCTAssertEqual(deleted, ["1.", "2.", "3."])
    }

    func testHeadingReturnAtEndStartsAParagraph() {
        load("headings")
        h.setCaret(11) // end of "Heading one"
        h.pressReturn()
        h.type("x")
        XCTAssertEqual(h.html, "<h1>Heading one</h1><p>x</p><h2>Heading two</h2><h3>Heading three</h3><p>Body text.</p>")
    }

    func testToolbarTurnsAParagraphIntoAListAndBack() {
        load("paragraph")
        h.setCaret(3)
        h.editor.setBlockType("ol")
        h.settle()
        XCTAssertEqual(h.html, "<ol><li><p>A plain paragraph.</p></li></ol><p></p>")
        XCTAssertEqual(h.markers(), ["1."])
        h.editor.setBlockType("p")
        h.settle()
        XCTAssertEqual(h.html, "<p>A plain paragraph.</p><p></p>")
    }

    func testBoldAndItalicOnASelection() {
        load("bulletList")
        h.select(4, 3)
        h.editor.toggleMark(.spikeBold)
        h.settle()
        XCTAssertEqual(h.html, "<ul><li><p>One</p></li><li><p><strong>Two</strong></p></li><li><p>Three</p></li></ul><p></p>")
        h.select(5, 2)
        h.editor.toggleMark(.spikeItalic)
        h.settle()
        XCTAssertEqual(h.html, "<ul><li><p>One</p></li><li><p><strong>T<em>wo</em></strong></p></li><li><p>Three</p></li></ul><p></p>")
        h.select(4, 3)
        h.editor.toggleMark(.spikeBold)
        h.settle()
        XCTAssertEqual(h.html, "<ul><li><p>One</p></li><li><p>T<em>wo</em></p></li><li><p>Three</p></li></ul><p></p>")
    }

    func testBoldTypingFromACaret() {
        load("paragraph")
        h.setCaret(18)
        h.editor.toggleMark(.spikeBold)
        h.type(" Yes")
        XCTAssertEqual(h.html, "<p>A plain paragraph.<strong> Yes</strong></p>")
    }
}
