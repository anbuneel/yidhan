import Foundation
import Testing
@testable import YidhanCore

/// The text a note's share menu copies and prints, and its file names.
@Suite struct NoteShareTests {
    private func blocks(_ html: String) throws -> [PrintedBlock] {
        PrintedBlock.blocks(of: try NoteHTMLParser.parse(html))
    }

    private func text(_ html: String, title: String = "T") throws -> String {
        NoteCopyText.text(title: title, document: try NoteHTMLParser.parse(html))
    }

    private func task(_ words: String, checked: Bool, nested: String = "") -> String {
        "<li data-type=\"taskItem\" data-checked=\"\(checked)\"><label><input type=\"checkbox\"><span></span></label><div><p>\(words)</p>\(nested)</div></li>"
    }

    // MARK: Text

    /// The same note copies the same, whether the editor opens it or only the reader does.
    @Test func readOnlyTextMatchesTheEditorsText() throws {
        let html = "<h1>Head</h1><p>one<br>two</p><ul><li><p>a</p></li><li><p><strong>b</strong></p></li></ul><ol><li><p>x</p></li></ol><ol><li><p>y</p></li></ol>"
        let editable = try EditorKit.note(html).document
        #expect(try text(html) == NoteCopyText.text(title: "T", document: editable))
        #expect(try text("<p></p>", title: "") == "Untitled\n\n")
    }

    @Test func textKeepsTasksQuotesRulesCodeAndNesting() throws {
        let html = "<ul data-type=\"taskList\">" + task("open", checked: false) + task("done", checked: true) + "</ul>"
            + "<blockquote><p>one<br>two</p><p>three</p></blockquote><hr><pre><code>if a {\n  b\n}</code></pre>"
            + "<ul><li><p>top</p><ol><li><p>inner</p></li></ol></li></ul>"
        #expect(try text(html) == "T\n\n[ ] open\n[x] done\n> one\n> two\n> three\n---\nif a {\n  b\n}\n• top\n  1. inner")
    }

    @Test func aRefusedLinkCopiesItsWordsAndNotItsTarget() throws {
        #expect(try text("<p><a href=\"javascript:alert(1)\">words</a></p>") == "T\n\nwords")
    }

    // MARK: Blocks

    @Test func onlyTheFirstBlockOfAnItemHasTheMarker() throws {
        let item = try blocks("<ul><li><p>a</p><p>b</p></li></ul>")
        #expect(item.map(\.marker) == [.bullet, nil])
        #expect(item.map(\.listDepth) == [1, 1])
    }

    @Test func anItemThatOpensWithAListKeepsItsOwnMarker() throws {
        let item = try blocks("<ul><li><ol><li><p>a</p></li></ol></li></ul>")
        #expect(item.map(\.marker) == [.bullet, .number(1)])
        #expect(item.map(\.listDepth) == [1, 2])
        #expect(item.map(\.text) == ["", "a"])
    }

    /// A struck task strikes what is under it, and not the next task.
    @Test func aCheckedTaskStrikesItsNestedTasksOnly() throws {
        let html = "<ul data-type=\"taskList\">"
            + task("done", checked: true, nested: "<ul data-type=\"taskList\">" + task("inner", checked: false) + "</ul>")
            + task("next", checked: false) + "</ul>"
        let found = try blocks(html)
        #expect(found.map(\.text) == ["done", "inner", "next"])
        #expect(found.map(\.isStruck) == [true, true, false])
        #expect(found.map(\.marker) == [.checkbox(isChecked: true), .checkbox(isChecked: false), .checkbox(isChecked: false)])
    }

    @Test func deepHeadingsAreParagraphsAndUnknownTagsKeepTheirWords() throws {
        let found = try blocks("<h3>a</h3><h5>b</h5><section><p>c</p></section>loose")
        #expect(found.map(\.kind) == [.heading(3), .paragraph, .paragraph, .paragraph])
        #expect(found.map(\.text) == ["a", "b", "c", "loose"])
    }

    // MARK: File names

    @Test func fileNamesKeepAnyScriptAndDropWhatAFileCannotHold() {
        func name(_ title: String) -> String { NoteShareCopy.fileName(title: title, fileExtension: "pdf") }
        #expect(name("Trip plan") == "Trip plan.pdf")
        #expect(name("தமிழ் குறிப்பு") == "தமிழ் குறிப்பு.pdf")
        #expect(name("a/b\\c:d\n e") == "a b c d e.pdf")
        #expect(name("../../etc") == "etc.pdf")
        #expect(name("") == "Untitled.pdf")
        #expect(name(" ./. ") == "Untitled.pdf")
        #expect(name(String(repeating: "a", count: 200)) == String(repeating: "a", count: 50) + ".pdf")
        #expect(name("👩‍💻 notes") == "👩‍💻 notes.pdf")
    }
}
