import Foundation
import Testing
@testable import YidhanCore

// Where the gate must NOT open a note for editing, written before the cases where it
// should. Every input is synthetic.

private func reason(_ html: String) -> ReadOnlyReason? {
    if case .readOnly(let reason) = FidelityGate.check(html) { return reason }
    return nil
}

private func model(_ html: String) -> EditableDocument? {
    if case .editable(let document) = FidelityGate.check(html) { return document }
    return nil
}

@Suite struct FidelityGateShouldNotFire {
    /// Every feature outside the v1 subset, as the web stores it.
    @Test(arguments: [
        ("<pre><code class=\"language-js\">let x = 1</code></pre><p></p>", ReadOnlyReason.notStoredForm),
        ("<p><a target=\"_blank\" rel=\"noopener noreferrer\" href=\"javascript:alert(1)\">link</a></p>", .link),
        ("<p><u>under</u> <a target=\"_blank\" rel=\"noopener noreferrer\" href=\"javascript:alert(1)\">link</a></p>", .link),
        ("<p><code>c</code></p><blockquote class=\"x\"><p>quote</p></blockquote><p></p>", .notStoredForm),
        ("<p><mark>m</mark></p><pre class=\"x\"><code>x</code></pre><p></p>", .notStoredForm),
        ("<p><s>s</s></p><hr class=\"x\"><p>b</p>", .notStoredForm),
        ("<pre>plain</pre><p></p>", .notStoredForm),
        ("<pre><code>a\u{2028}b</code></pre><p></p>", .whitespace),
        ("<blockquote></blockquote><p></p>", .notStoredForm),
        ("<blockquote><p style=\"text-align:center;\">c</p></blockquote><p></p>", .textAlign),
        ("<blockquote><ul><li><p>a</p><blockquote><ul><li><p>b</p></li></ul></blockquote></li></ul></blockquote><p></p>", .listItemContent),
        ("<p style=\"text-align: centre;\"><u>centred</u></p>", .textAlign),
        ("<ul><li><p><u>one</u></p><blockquote><ul><li><p><code>two</code></p></li></ul></blockquote></li></ul><p></p>", .listItemContent),
        ("<blockquote style=\"text-align: center;\"><p>quote</p></blockquote><p></p>", .attribute),
        ("<p>a</p><hr/><p>b</p>", .notStoredForm),
        ("<p style=\"text-align: start;\">centred</p>", .textAlign),
        ("<h2 style=\"TEXT-ALIGN: right;\">right</h2><p></p>", .textAlign),
        ("<p style=\"text-align: center; color: red;\">two</p>", .textAlign),
        ("<p style=\"color: red;\">red</p>", .attribute),
        ("<h4>four</h4>", .headingLevel),
        ("<ul data-type=\"taskList\"><li data-checked=\"false\" data-type=\"taskItem\"><label><input type=\"checkbox\" disabled=\"\"><span></span></label><div><h2>todo</h2><p>two</p></div></li></ul><p></p>", .listItemContent),
        ("<ul data-type=\"taskList\"><li data-checked=\"true\" data-type=\"taskItem\"><label><input type=\"checkbox\" checked=\"\" disabled=\"\"><span></span></label><div><p><u>done</u></p><blockquote><p>q</p><ul data-type=\"taskList\"><li data-checked=\"false\" data-type=\"taskItem\"><label><input type=\"checkbox\" disabled=\"\"><span></span></label><div><p>two</p></div></li></ul></blockquote></div></li></ul><p></p>", .listItemContent),
        ("<ul><li><p>outer</p><ul><li><hr><p>two</p></li></ul></li></ul><p></p>", .listItemContent),
        ("<ul><li><p>outer</p><ul><li><p>inner</p></li></ul><blockquote><ol><li><p>after</p></li></ol></blockquote></li></ul><p></p>", .listItemContent),
        ("<ul><li><p>outer</p><ul><li><p><a target=\"_blank\" rel=\"noopener noreferrer\" href=\"javascript:alert(1)\">inner</a></p></li></ul></li></ul><p></p>", .link),
        ("<ul><li><p>outer</p><ul><li><p>inner</p><blockquote><blockquote><ul><li><p>q</p></li></ul></blockquote></blockquote></li></ul></li></ul><p></p>", .listItemContent),
        ("<ul><li><h2>one</h2><p>two</p></li></ul><p></p>", .listItemContent),
    ])
    func featureOutsideTheSubsetIsReadOnly(html: String, expected: ReadOnlyReason) {
        #expect(reason(html) == expected)
        #expect(model(html) == nil)
    }

    @Test(arguments: [
        ("<p><span>x</span></p>", ReadOnlyReason.otherElement),
        ("<div><p>x</p></div>", .otherElement),
        ("<p><blink>x</blink></p>", .otherElement),
        ("<p data-type=\"x\">x</p>", .attribute),
        ("<p style=\"color: red;\">x</p>", .attribute),
        ("<p class=\"x\">x</p>", .notStoredForm),
        ("<p><a href=\"javascript:alert(1)\">x</a></p>", .link),
        ("<p><mark data-color=\"#ffcc00\">x</mark></p>", .notStoredForm),
        ("<p><mark class=\"x\">x</mark></p>", .notStoredForm),
        ("<p><code style=\"color: red;\">x</code></p>", .attribute),
        ("<p><u data-x=\"1\">x</u></p>", .notStoredForm),
        ("<p><kbd>x</kbd></p>", .otherElement),
    ])
    func unknownTagsAttributesAndScriptLinksAreReadOnly(html: String, expected: ReadOnlyReason) {
        #expect(reason(html) == expected)
    }

    /// HTML the web would rewrite on load. The gate refuses it; it never repairs it.
    @Test(arguments: [
        ("<p>a<br />b</p>", ReadOnlyReason.notStoredForm),
        ("<p>&quot;x&quot;</p>", .notStoredForm),
        ("<p><em><strong>x</strong></em></p>", .notStoredForm),
        ("<p><strong>a</strong><strong>b</strong></p>", .notStoredForm),
        ("<p><strong></strong></p>", .notStoredForm),
        ("<p><b>x</b></p>", .notStoredForm),
        ("<p><del>x</del></p>", .notStoredForm),
        ("<p><strike>x</strike></p>", .notStoredForm),
        ("<p><u><s>x</s></u></p>", .notStoredForm),
        ("<p><mark><u>x</u></mark></p>", .notStoredForm),
        ("<p><code><strong>x</strong></code></p>", .notStoredForm),
        ("<p><strong><code>x</code></strong></p>", .notStoredForm),
        ("<p><code>a<em>b</em></code></p>", .notStoredForm),
        ("<p><u>a</u><u>b</u></p>", .notStoredForm),
        ("loose text", .looseContent),
        ("<p>a</p>tail", .looseContent),
        ("<p>a\nb</p>", .whitespace),
        ("<p>a\tb</p>", .whitespace),
        ("<p>a\u{2028}b</p>", .whitespace),
        ("<ol start=\"3\"><li><p>three</p></li></ol><p></p>", .notStoredForm),
        ("<p>a</p>\n<p>b</p>", .notStoredForm),
        ("<p>a<!-- c -->b</p>", .notStoredForm),
        ("<ul></ul>", .emptyList),
        ("<ul><li></li></ul><p></p>", .listItemContent),
    ])
    func notTheStoredFormIsReadOnly(html: String, expected: ReadOnlyReason) {
        #expect(reason(html) == expected)
    }

    /// The text view keeps an empty last block's kind (167-3), so these open editable,
    /// with their bytes unchanged.
    @Test(arguments: ["<p>a</p><h1></h1>", "<ul><li><p>a</p></li><li><p></p></li></ul>", "<h2></h2>", "<ol><li><p></p></li></ol>"])
    func aNoteEndingInAnEmptyBlockIsEditable(html: String) throws {
        let document = try #require(model(html))
        #expect(NoteHTMLSerializer.serialize(document).utf8.elementsEqual(html.utf8))
    }

    /// Long items (171-4): an item that holds blocks after its first paragraph opens
    /// editable, and the serializer writes it back byte for byte. Close to the read-only
    /// forms above: a quote in an item, but no list in that quote.
    @Test(arguments: [
        "<ul><li><p>one</p><p>two</p></li></ul><p></p>",
        "<ul><li><p>a</p><blockquote><p>q</p><blockquote><p>r</p></blockquote></blockquote></li></ul><p></p>",
        "<ul><li><p>a</p><ul><li><p>b</p></li></ul><p>c</p><hr><pre><code>d</code></pre><h3>e</h3></li></ul><p></p>",
        "<blockquote><ol><li><p>a</p><p style=\"text-align: right;\">b</p></li></ol></blockquote><p></p>",
        "<ul><li><p>a</p><p></p></li></ul>",
    ])
    func aLongItemIsEditable(html: String) throws {
        let document = try #require(model(html))
        #expect(NoteHTMLSerializer.serialize(document).utf8.elementsEqual(html.utf8))
    }

    /// The gate is a pure function of the input: it hands back no rewritten HTML, so a
    /// read-only note's bytes cannot change through it.
    @Test func readOnlyCarriesNoRewrittenHTML() {
        let html = "<p><a href=\"javascript:alert(1)\">x</a></p>"
        let before = Array(html.utf8)
        #expect(FidelityGate.check(html) == .readOnly(.link))
        #expect(Array(html.utf8) == before)
    }

    @Test func openingANoteThatEndsInAListOrHeadingAddsNoParagraph() throws {
        for html in ["<p>a</p><ul><li><p>end</p></li></ul>", "<ol><li><p>end</p></li></ol>", "<p>a</p><h3>end</h3>", "<h1>alone</h1>"] {
            let document = try #require(model(html))
            #expect(NoteHTMLSerializer.serialize(document).utf8.elementsEqual(html.utf8))
            if case .paragraph? = document.blocks.last {
                Issue.record("a paragraph was added on load: \(html)")
            }
        }
    }

    @Test func composedAndDecomposedStayDistinct() throws {
        let composed = "<p>caf\u{E9}</p>"
        let decomposed = "<p>cafe\u{301}</p>"
        // Swift calls these equal. The bytes are not.
        #expect(composed == decomposed)
        #expect(!composed.utf8.elementsEqual(decomposed.utf8))

        let composedModel = try #require(model(composed))
        let decomposedModel = try #require(model(decomposed))
        #expect(composedModel != decomposedModel)
        #expect(Array(NoteHTMLSerializer.serialize(composedModel).utf8) == Array(composed.utf8))
        #expect(Array(NoteHTMLSerializer.serialize(decomposedModel).utf8) == Array(decomposed.utf8))
        #expect(Array(NoteHTMLSerializer.serializeForSave(decomposedModel).utf8) == Array(decomposed.utf8))
    }

    @Test func emptyNoteAndOneEmptyParagraphAreDistinct() throws {
        let empty = try #require(model(""))
        let oneParagraph = try #require(model("<p></p>"))
        #expect(empty.blocks.isEmpty)
        #expect(oneParagraph.blocks == [.paragraph([])])
        #expect(NoteHTMLSerializer.serialize(empty) == "")
        #expect(NoteHTMLSerializer.serialize(oneParagraph) == "<p></p>")
    }
}

@Suite struct FidelityGateEditable {
    @Test func buildsTheModel() throws {
        let html = "<h2>Title</h2><p><strong>bold <em>both</em></strong><em> it</em><br>next</p><ol><li><p>one</p></li><li><p></p></li><li><p>three</p></li></ol><p></p>"
        let document = try #require(model(html))
        #expect(document.blocks == [
            .heading(.two, [.text("Title", [])]),
            .paragraph([
                .text("bold ", .bold), .text("both", [.bold, .italic]), .text(" it", .italic),
                .hardBreak([]), .text("next", []),
            ]),
            .orderedList([
                EditableListItem(content: [.text("one", [])]),
                EditableListItem(content: []),
                EditableListItem(content: [.text("three", [])]),
            ]),
            .paragraph([]),
        ])
    }

    @Test func decodesEntitiesOnce() throws {
        let document = try #require(model("<p>&amp;lt; &lt; &gt; &amp; &nbsp;\"'</p>"))
        #expect(document.blocks == [.paragraph([.text("&lt; < > & \u{A0}\"'", [])])])
    }

    @Test func aHardBreakInsideBoldCarriesBold() throws {
        let document = try #require(model("<p><strong>a<br>b</strong></p>"))
        #expect(document.blocks == [.paragraph([.text("a", .bold), .hardBreak(.bold), .text("b", .bold)])])
    }
}
