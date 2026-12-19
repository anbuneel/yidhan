import Foundation
import Testing
@testable import YidhanCore

/// Every `edit` and `checklistEdit` case in `web-note-html.json`: the same note, the same
/// keys, commands and box taps, and iOS must store what the web stores, byte for byte,
/// with the caret in the same place. Where iOS differs on purpose the case says what iOS
/// stores and why.
@Suite struct EditorListCorpusTests {
    static let cases = WebNoteCorpus.loaded.cases.filter { $0.source == "edit" || $0.source == "checklistEdit" }

    @Test func thereAreListEditCases() {
        #expect(Self.cases.count >= 100)
    }

    @Test(arguments: cases)
    func iOSStoresWhatTheWebStores(entry: WebNoteCorpus.Case) throws {
        let steps = try #require(entry.steps)
        let web = try #require(entry.storedAfterEdit)
        let driver = try EditorDriver(entry.stored)
        for step in steps { driver.run(step) }

        let saved = driver.saved
        let expected = entry.ios?.stored ?? web
        #expect(Array(saved.utf8) == Array(expected.utf8), "saved \(saved)")
        let caret = entry.ios?.caret ?? entry.caretAfterEdit
        #expect(driver.caretPoint == caret, "caret")

        // What iOS saved opens editable again and serializes to the same bytes.
        guard case .editable(let document) = FidelityGate.check(saved) else {
            Issue.record("the save is not editable: \(saved)")
            return
        }
        #expect(Array(NoteHTMLSerializer.serialize(document).utf8) == Array(saved.utf8))
    }

    /// iOS differs for two reasons only, and says why. Where the reason is the subset,
    /// the web's result really is outside it.
    @Test(arguments: cases.filter { $0.ios != nil })
    func iOSDiffersOnlyForAStatedReason(entry: WebNoteCorpus.Case) throws {
        let web = try #require(entry.storedAfterEdit)
        let difference = try #require(entry.ios)
        #expect(!difference.why.isEmpty)
        #expect(["outsideSubset", "trailingParagraph"].contains(difference.reason))
        if difference.reason == "outsideSubset", case .editable = FidelityGate.check(web) {
            Issue.record("the web's result is editable, so iOS should match it: \(web)")
        }
    }
}
