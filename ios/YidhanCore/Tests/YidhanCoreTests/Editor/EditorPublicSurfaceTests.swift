import Foundation
import Testing
// Not `@testable`. This file sees YidhanCore as the app does: public API only.
import YidhanCore

/// A read-only note can never reach the editor, by type.
///
/// The editor (`ios/Yidhan/Editor/`) is built from an `EditableNote`, and
/// `EditableNote` has no public initializer: from the app, `FidelityGate.open` is the
/// only way to get one, and its `.readOnly` case carries a reason and nothing else.
/// `EditableNote(storedHTML:document:)` does not compile in this file, which is the
/// point; a test cannot show a compile failure, so this one walks the only path there is.
@Suite("Editor: the public surface")
struct EditorPublicSurfaceTests {
    @Test(arguments: [
        "<ul data-type=\"taskList\"><li data-checked=\"false\" data-type=\"taskItem\"><label><input type=\"checkbox\" disabled=\"\"><span></span></label><div><p>x</p><blockquote><ul><li><p>y</p></li></ul></blockquote></div></li></ul>",
        "<ul data-type=\"taskList\"><li data-checked=\"true\" data-type=\"taskItem\"><label><input type=\"checkbox\" checked=\"\" disabled=\"\"><span></span></label><div><p><a href=\"https://example.com/\">x</a></p></div></li></ul>",
        "<p style=\"text-align:center;\">x</p>",
        "<p><a href=\"javascript:alert(1)\">x</a></p>",
        "<p>a<br />b</p>",
        "<ul><li><p>a</p><ul><li><h2>b</h2><p>c</p></li></ul></li></ul>",
    ])
    func aRefusedNoteGivesNothingTheEditorCanTake(html: String) {
        switch FidelityGate.open(html) {
        case .editable:
            Issue.record("opened editable: \(html)")
        case .readOnly:
            break
        }
    }

    @Test func anEditableNoteOpensASessionThroughThePublicAPI() throws {
        guard case .editable(let note) = FidelityGate.open("<p>a</p>") else {
            Issue.record("not editable")
            return
        }
        let session = EditorSession(note: note, storage: NSMutableAttributedString())
        #expect(!session.isChanged)
        #expect(session.takeSave() == nil)
    }
}
