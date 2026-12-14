import Foundation
import Testing
@testable import YidhanCore

/// Select all, then type, delete or paste, and a selection across numbered items typed
/// over. The web's result for the short cases is in the corpus
/// (`list/selectionOfEverything*`, `paste/htmlOverEverything`); these run the same edits
/// on a note with every v1 block, and undo each one with the snapshot the app's undo
/// uses. The app's self-check runs them through a real text view
/// (`ios/Yidhan/Debug/EditorSelfCheck.swift`).
@Suite("Editor: select all, then edit")
struct EditorSelectAllTests {
    static let mixed = "<h1>Title</h1><p>one<br>two</p><ul><li><p>dot</p></li><li><p>dash</p></li></ul><ol><li><p>first</p></li><li><p>second</p></li><li><p>third</p></li></ol><p>end</p>"

    /// Runs an edit, checks the storage matches the model, then undoes it with the
    /// snapshot taken before and checks the note is back byte for byte.
    private func editThenUndo(_ html: String, _ edit: (EditorDriver) -> Void) throws -> (saved: String, caret: Int) {
        let driver = try EditorDriver(html)
        let before = driver.engine.snapshot()
        edit(driver)
        let saved = driver.saved
        let caret = driver.selection.location
        #expect(driver.selection.length == 0)
        #expect(driver.engine.string as String == EditorText.content(for: driver.session.document).text.string, "storage and model differ")
        driver.engine.restore(before)
        driver.session.contentDidChange()
        #expect(EditorKit.bytes(EditorKit.html(driver.session)) == EditorKit.bytes(html), "undo left \(EditorKit.html(driver.session))")
        #expect(!driver.session.isChanged)
        return (saved, caret)
    }

    private func selectAll(_ driver: EditorDriver) {
        driver.select(NSRange(location: 0, length: driver.engine.string.length))
    }

    // MARK: Where it must not fire

    @Test func aSelectionInsideOneItemTypedOverLeavesTheOtherItems() throws {
        let result = try editThenUndo(Self.mixed) { driver in
            driver.select(NSRange(location: EditorKit.location(of: "second", in: driver.session) + 1, length: 3))
            driver.type("X")
        }
        #expect(result.saved == "<h1>Title</h1><p>one<br>two</p><ul><li><p>dot</p></li><li><p>dash</p></li></ul><ol><li><p>first</p></li><li><p>sXnd</p></li><li><p>third</p></li></ol><p>end</p>")
    }

    @Test func aCaretMovedAfterSelectAllReplacesNothing() throws {
        let result = try editThenUndo(Self.mixed) { driver in
            selectAll(driver)
            driver.at(driver.engine.string.length)
            driver.type("!")
        }
        #expect(result.saved == "<h1>Title</h1><p>one<br>two</p><ul><li><p>dot</p></li><li><p>dash</p></li></ul><ol><li><p>first</p></li><li><p>second</p></li><li><p>third</p></li></ol><p>end!</p>")
    }

    @Test func selectAllInAnEmptyNoteThenTypeAddsNoParagraph() throws {
        let result = try editThenUndo("<p></p>") { driver in
            selectAll(driver)
            driver.type("z")
        }
        #expect(result.saved == "<p>z</p>")
        #expect(result.caret == 1)
    }

    // MARK: The edits

    /// The heading the selection starts in keeps its kind, as ProseMirror's replace does.
    @Test func selectAllThenTypeLeavesTheTypedCharacterInTheFirstBlock() throws {
        let result = try editThenUndo(Self.mixed) { driver in
            selectAll(driver)
            driver.type("z")
        }
        #expect(result.saved == "<h1>z</h1><p></p>")
        #expect(result.caret == 1)
    }

    /// iOS leaves one empty paragraph; the web leaves two from a heading
    /// (`list/selectionOfEverythingFromAHeading`, reason `trailingParagraph`).
    @Test func selectAllThenDeleteLeavesOneEmptyParagraph() throws {
        let result = try editThenUndo(Self.mixed) { driver in
            selectAll(driver)
            driver.press(.deleteBackward)
        }
        #expect(result.saved == "<p></p>")
        #expect(result.caret == 0)
    }

    @Test func selectAllThenPastePlainText() throws {
        let result = try editThenUndo(Self.mixed) { driver in
            selectAll(driver)
            driver.paste(.pasteText("pasted\nwords", marks: driver.engine.pasteContextMarks(at: driver.selection)))
        }
        #expect(result.saved == "<h1>pasted</h1><p>words</p>")
        #expect(result.caret == ("pasted\nwords" as NSString).length)
    }

    @Test func aSelectionFromOneNumberedItemIntoAnotherTypedOver() throws {
        let start = try EditorDriver(Self.mixed).engine.string.range(of: "first").location + 2
        let result = try editThenUndo(Self.mixed) { driver in
            let end = EditorKit.location(of: "second", in: driver.session) + 3
            driver.select(NSRange(location: start, length: end - start))
            driver.type("X")
        }
        #expect(result.saved == "<h1>Title</h1><p>one<br>two</p><ul><li><p>dot</p></li><li><p>dash</p></li></ul><ol><li><p>fiXond</p></li><li><p>third</p></li></ol><p>end</p>")
        #expect(result.caret == start + 1)
    }
}
