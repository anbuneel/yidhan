import Foundation
import Testing
@testable import YidhanCore

// Fixtures are hand-written stored-form HTML (what sanitizeHtml leaves after getHTML()).
// They are renderer test inputs, not the contract corpus. They are read from the source
// tree, so the test target needs no resource declaration.
enum Fixture {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

    static func html(_ name: String) throws -> String {
        try String(contentsOf: directory.appendingPathComponent("\(name).html"), encoding: .utf8)
    }

    static func document(_ name: String) throws -> NoteDocument {
        try NoteHTMLParser.parse(html(name))
    }

    static var names: [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return files.filter { $0.hasSuffix(".html") }.map { String($0.dropLast(5)) }.sorted()
    }
}

/// Every piece of display text in a document, in order, marks ignored.
func allText(_ blocks: [NoteBlock]) -> String {
    blocks.map(blockText).joined(separator: "|")
}

private func blockText(_ block: NoteBlock) -> String {
    switch block {
    case .paragraph(let p): InlineRun.plainText(for: p.content)
    case .heading(let h): InlineRun.plainText(for: h.content)
    case .looseInline(let content): InlineRun.plainText(for: content)
    case .blockquote(let q): allText(q.blocks)
    case .container(let c): allText(c.blocks)
    case .codeBlock(let c): c.text
    case .horizontalRule: "—"
    case .bulletList(let l), .orderedList(let l): l.items.map { allText($0.blocks) }.joined(separator: "|")
    case .taskList(let l): l.items.map { allText($0.blocks) }.joined(separator: "|")
    }
}

func text(_ value: String) -> [NoteInline] { [.text(value)] }

// MARK: - Should not fire

@Suite("Unsafe and unknown HTML")
struct UnsafeHTMLTests {
    @Test func scriptStyleAndIframeAreDroppedWithTheirContent() throws {
        let doc = try Fixture.document("unsafe")
        let all = allText(doc.blocks)
        #expect(!all.contains("alert"))
        #expect(!all.contains("color: red"))
        #expect(!all.contains("iframe text"))
        #expect(!all.contains("<"))
    }

    @Test func eventHandlerAndClassAttributesNeverReachTheModel() throws {
        let doc = try NoteHTMLParser.parse(#"<p onclick="alert(1)" onmouseover="x()" class="big" data-x="1" style="text-align: center;">Text</p>"#)
        #expect(doc.blocks == [.paragraph(Paragraph(attributes: [HTMLAttribute(name: "style", value: "text-align: center;")], content: text("Text")))])
    }

    @Test func unknownBlockAndInlineTagsKeepTheirText() throws {
        let doc = try Fixture.document("unsafe")
        let all = allText(doc.blocks)
        #expect(all.contains("Unknown block keeps its text."))
        #expect(all.contains("An unknown inline tag keeps its text."))
        #expect(all.contains("Inside a section."))
        #expect(all == "Before.|Paragraph with a handler.|Unknown block keeps its text.|An unknown inline tag keeps its text.|Inside a section.|After.")
    }

    @Test func unknownBlockBecomesAContainer() throws {
        let doc = try NoteHTMLParser.parse("<custom-block>Words</custom-block>")
        #expect(doc.blocks == [.container(Container(tag: "custom-block", blocks: [.looseInline(text("Words"))]))])
    }

    @Test func imagesAndMediaLeaveNothingInTheModel() throws {
        let doc = try NoteHTMLParser.parse(#"<p>a<img src="https://example.com/x.png">b</p><video src="https://example.com/v.mp4"></video><audio src="https://example.com/a.mp3"></audio><object data="https://example.com/o"></object>"#)
        #expect(doc.blocks == [.paragraph(Paragraph(content: [.text("a"), .text("b")]))])
    }

    @Test func markupInTextStaysText() throws {
        let doc = try NoteHTMLParser.parse("<p>&lt;script&gt;alert(1)&lt;/script&gt;</p>")
        #expect(doc.blocks == [.paragraph(Paragraph(content: text("<script>alert(1)</script>")))])
    }

    @Test func parsingMakesNoNetworkRequest() throws {
        RecordingURLProtocol.start()
        defer { RecordingURLProtocol.stop() }
        for name in Fixture.names {
            _ = try Fixture.document(name)
        }
        _ = try NoteHTMLParser.parse(#"<img src="https://example.com/a.png"><link rel="stylesheet" href="https://example.com/s.css"><p style="background:url(https://example.com/b.png)">x</p><iframe src="https://example.com"></iframe>"#)
        #expect(RecordingURLProtocol.requests.isEmpty)
    }
}

/// Records any request made through URL loading while registered.
final class RecordingURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) private static var recorded: [URL] = []
    private static let lock = NSLock()

    static var requests: [URL] { lock.withLock { recorded } }

    static func start() {
        lock.withLock { recorded = [] }
        URLProtocol.registerClass(RecordingURLProtocol.self)
    }

    static func stop() { URLProtocol.unregisterClass(RecordingURLProtocol.self) }

    override class func canInit(with request: URLRequest) -> Bool {
        if let url = request.url { lock.withLock { recorded.append(url) } }
        return false
    }
}

@Suite("Code block text")
struct CodeBlockTests {
    @Test func entitiesDecodeExactlyOnceAndWhitespaceIsKept() throws {
        let doc = try Fixture.document("code-block")
        guard case .codeBlock(let code) = doc.blocks[1] else {
            Issue.record("expected a code block, got \(doc.blocks[1])")
            return
        }
        #expect(code.text == "function greet(name) {\n\treturn `<p>${name}</p>`;\n}\n\n    four leading spaces\n&lt; stays as written")
        #expect(code.codeAttributes == [])
    }

    @Test func preWithoutCodeKeepsItsText() throws {
        let doc = try NoteHTMLParser.parse("<pre>a  b\n  c</pre>")
        #expect(doc.blocks == [.codeBlock(CodeBlock(codeAttributes: nil, text: "a  b\n  c"))])
    }

    @Test func markupInsideACodeBlockKeepsItsTextAndBreaksBecomeNewlines() throws {
        let doc = try NoteHTMLParser.parse("<pre><code>one<br>two <strong>three</strong></code></pre>")
        guard case .codeBlock(let code) = doc.blocks.first else {
            Issue.record("expected a code block")
            return
        }
        #expect(code.text == "one\ntwo three")
    }
}

@Suite("Empty and edge documents")
struct EdgeDocumentTests {
    @Test func emptyNoteHasNoBlocks() throws {
        #expect(try Fixture.document("empty").blocks.isEmpty)
        #expect(try NoteHTMLParser.parse("   ").blocks.isEmpty)
    }

    @Test func onlyEmptyParagraphs() throws {
        let doc = try Fixture.document("empty-paragraphs")
        #expect(doc.blocks == Array(repeating: .paragraph(Paragraph(content: [])), count: 3))
    }

    @Test func endingInAHeading() throws {
        let doc = try Fixture.document("ends-with-heading")
        #expect(doc.blocks.count == 2)
        #expect(doc.blocks.last == .heading(Heading(level: 2, content: text("The last block"))))
    }

    @Test func malformedHTMLLosesNoText() throws {
        let doc = try Fixture.document("malformed")
        let all = allText(doc.blocks)
        for words in ["Unclosed paragraph", "Second", "bold", "both", "Loose text at the end", "Unclosed heading", "Quote with no paragraph"] {
            #expect(all.contains(words), "lost \(words)")
        }
    }

    @Test func aBlockInsideAnUnclosedInlineStaysABlock() throws {
        let doc = try NoteHTMLParser.parse("<p><strong>bold</p>after<h2>Heading</h2>")
        // The parser reopens <strong> after the paragraph, so "after" and the heading sit inside it.
        guard case .container(let container) = doc.blocks.last else {
            Issue.record("expected a container, got \(doc.blocks)")
            return
        }
        #expect(container.tag == "strong")
        #expect(container.blocks == [.looseInline(text("after")), .heading(Heading(level: 2, content: text("Heading")))])
    }

    @Test(arguments: ["<p>", "</p>", "<p><strong>", "<<p>>", "<p a=\"", "<ul><li>", "<pre><code>", "<blockquote><blockquote>", "&", "&#xD800;", "<br/>"])
    func fragmentsDoNotCrash(_ html: String) throws {
        _ = try NoteHTMLParser.parse(html)
    }

    @Test func unicodeIsKeptByteForByte() throws {
        let doc = try Fixture.document("unicode")
        guard case .paragraph(let first) = doc.blocks[0], case .text(let stored) = first.content.first else {
            Issue.record("expected a text paragraph")
            return
        }
        // Composed and decomposed forms stay distinct in bytes, though Swift calls them equal.
        #expect(Array(stored.utf8) == Array("Composed: caf\u{e9}. Decomposed: cafe\u{301}.".utf8))
        #expect(doc.blocks.count == 5)
        #expect(allText(doc.blocks).contains("\u{1F469}\u{200D}\u{1F469}\u{200D}\u{1F467}"))
        #expect(allText(doc.blocks).contains("שלום עולם"))
    }

    @Test func aLongNoteParses() throws {
        let html = String(repeating: "<p>Paragraph text.</p><h2>Heading</h2>", count: 2500)
        #expect(try NoteHTMLParser.parse(html).blocks.count == 5000)
    }
}

@Suite("Text alignment")
struct TextAlignTests {
    @Test(arguments: [
        ("text-align: left;", TextAlign.left),
        ("text-align: center;", .center),
        ("text-align: right;", .right),
        ("text-align: justify;", .justify),
        ("text-align:center", .center),
        ("  TEXT-ALIGN : Right ;  ", .right),
    ])
    func allowedValues(style: String, expected: TextAlign) {
        #expect(TextAlign(style: style, tag: "p") == expected)
    }

    @Test(arguments: [
        "text-align: start;", "text-align: end;", "text-align: centre;", "text-align: center; color: red;",
        "color: red;", "text-align: center;;", "text-align: center !important;", "", "text-align:",
    ])
    func otherStylesAreIgnored(style: String) {
        #expect(TextAlign(style: style, tag: "p") == nil)
    }

    @Test func onlyTheSanitizersTagsTakeAlignment() {
        for tag in ["p", "h1", "h2", "h3", "blockquote"] {
            #expect(TextAlign(style: "text-align: center;", tag: tag) == .center)
        }
        for tag in ["h4", "h5", "h6", "pre", "li", "div"] {
            #expect(TextAlign(style: "text-align: center;", tag: tag) == nil)
        }
    }

    @Test func fixtureAlignments() throws {
        let doc = try Fixture.document("text-align")
        let aligns: [TextAlign?] = doc.blocks.map {
            switch $0 {
            case .paragraph(let p): p.textAlign
            case .heading(let h): h.textAlign
            case .blockquote(let q): q.textAlign
            default: nil
            }
        }
        #expect(aligns == [.left, .center, .right, .justify, .center, nil, nil, nil, .right])
    }
}

// MARK: - Should fire: one test per block node

@Suite("Block nodes")
struct BlockNodeTests {
    @Test func paragraphs() throws {
        let doc = try Fixture.document("paragraphs")
        #expect(doc.blocks.count == 3)
        #expect(doc.blocks[0] == .paragraph(Paragraph(content: text("A first paragraph of plain text."))))
        #expect(doc.blocks[2] == .paragraph(Paragraph(content: text("Entities decode once: & <tag> \"quoted\" and a non-breaking\u{a0}space."))))
    }

    @Test func hardBreaks() throws {
        let doc = try Fixture.document("hard-breaks")
        #expect(doc.blocks[0] == .paragraph(Paragraph(content: [
            .text("Line one"), .hardBreak(attributes: []), .text("Line two"), .hardBreak(attributes: []), .text("Line three"),
        ])))
        #expect(doc.blocks[1] == .paragraph(Paragraph(content: [.text("Ends with a break"), .hardBreak(attributes: [])])))
        #expect(doc.blocks[2] == .paragraph(Paragraph(content: [.hardBreak(attributes: []), .text("Starts with a break")])))
    }

    @Test func headingsOneToThree() throws {
        let doc = try Fixture.document("headings")
        #expect(doc.blocks.count == 6)
        #expect(doc.blocks[0] == .heading(Heading(level: 1, content: text("Heading one"))))
        #expect(doc.blocks[2] == .heading(Heading(level: 2, content: text("Heading two"))))
        #expect(doc.blocks[4] == .heading(Heading(level: 3, content: text("Heading three"))))
    }

    @Test func headingsFourToSixKeepTheirLevel() throws {
        let doc = try Fixture.document("headings-4-to-6")
        #expect(doc.blocks.prefix(3) == [
            .heading(Heading(level: 4, content: text("Heading four"))),
            .heading(Heading(level: 5, content: text("Heading five"))),
            .heading(Heading(level: 6, content: text("Heading six"))),
        ])
    }

    @Test func blockquote() throws {
        let doc = try Fixture.document("blockquote")
        #expect(doc.blocks.count == 3)
        #expect(doc.blocks[1] == .blockquote(Blockquote(blocks: [
            .paragraph(Paragraph(content: text("A quoted paragraph that runs long enough to wrap onto a second line."))),
            .paragraph(Paragraph(content: text("A second quoted paragraph."))),
        ])))
    }

    @Test func horizontalRule() throws {
        let doc = try Fixture.document("horizontal-rule")
        #expect(doc.blocks == [
            .paragraph(Paragraph(content: text("Above the rule."))),
            .horizontalRule(attributes: []),
            .paragraph(Paragraph(content: text("Below the rule."))),
        ])
    }

    @Test func textAlignKeepsTheStoredStyle() throws {
        let doc = try Fixture.document("text-align")
        #expect(doc.blocks[1] == .paragraph(Paragraph(
            attributes: [HTMLAttribute(name: "style", value: "text-align: center;")],
            content: text("Centred paragraph.")
        )))
    }

    @Test func divIsAContainerThatKeepsItsBlocks() throws {
        let doc = try NoteHTMLParser.parse("<div><p>In a div</p></div><span>Loose span</span>")
        #expect(doc.blocks == [
            .container(Container(tag: "div", blocks: [.paragraph(Paragraph(content: text("In a div")))])),
            .looseInline([.element(InlineElement(mark: InlineMark(kind: .other, tag: "span"), content: text("Loose span")))]),
        ])
    }

    @Test func whitespaceBetweenBlocksIsDropped() throws {
        let doc = try NoteHTMLParser.parse("<p>a</p>\n  <p>b</p>\n")
        #expect(doc.blocks == [.paragraph(Paragraph(content: text("a"))), .paragraph(Paragraph(content: text("b")))])
    }

    @Test func everyFixtureParses() throws {
        #expect(Fixture.names.count >= 15)
        for name in Fixture.names {
            _ = try Fixture.document(name)
        }
    }
}

// MARK: - Parsed now, rendered by 166-4

@Suite("Marks and lists, parsed for 166-4")
struct MarksAndListsTests {
    @Test func marksKeepTheirTagAndOrder() throws {
        let doc = try NoteHTMLParser.parse("<p><strong><em>both</em></strong> <b>b</b></p>")
        #expect(doc.blocks == [.paragraph(Paragraph(content: [
            .element(InlineElement(mark: InlineMark(kind: .bold, tag: "strong"), content: [
                .element(InlineElement(mark: InlineMark(kind: .italic, tag: "em"), content: text("both"))),
            ])),
            .text(" "),
            .element(InlineElement(mark: InlineMark(kind: .bold, tag: "b"), content: text("b"))),
        ]))])
    }

    @Test func linkKeepsItsAllowedAttributesInOrder() throws {
        let doc = try Fixture.document("marks-and-lists-fallback")
        guard case .paragraph(let p) = doc.blocks[0] else {
            Issue.record("expected a paragraph")
            return
        }
        let link = p.content.compactMap { inline -> InlineMark? in
            if case .element(let element) = inline, element.mark.kind == .link { return element.mark }
            return nil
        }.first
        #expect(link?.attributes == [
            HTMLAttribute(name: "target", value: "_blank"),
            HTMLAttribute(name: "rel", value: "noopener noreferrer nofollow"),
            HTMLAttribute(name: "href", value: "https://example.com"),
        ])
    }

    @Test func listsAndTaskLists() throws {
        let doc = try Fixture.document("marks-and-lists-fallback")
        #expect(doc.blocks.count == 4)
        guard case .bulletList(let bullets) = doc.blocks[1],
              case .orderedList(let ordered) = doc.blocks[2],
              case .taskList(let tasks) = doc.blocks[3] else {
            Issue.record("expected bullet, ordered and task lists")
            return
        }
        #expect(bullets.items.count == 2)
        #expect(bullets.items[1].blocks.count == 2) // paragraph, nested list
        #expect(ordered.items.map { allText($0.blocks) } == ["First", "Second"])
        #expect(tasks.items.map(\.isChecked) == [true, false])
        #expect(tasks.items.map { allText($0.blocks) } == ["Done task", "Open task"])
        #expect(tasks.items[0].checkboxAttributes == [
            HTMLAttribute(name: "type", value: "checkbox"),
            HTMLAttribute(name: "checked", value: ""),
            HTMLAttribute(name: "disabled", value: ""),
        ])
    }

    @Test func textOutsideAListItemIsKept() throws {
        let doc = try NoteHTMLParser.parse("<ul>stray<li><p>item</p></li></ul>")
        guard case .bulletList(let list) = doc.blocks.first else {
            Issue.record("expected a list")
            return
        }
        #expect(list.items.map { allText($0.blocks) } == ["stray", "item"])
    }
}

// MARK: - Display whitespace

@Suite("Inline runs")
struct InlineRunTests {
    @Test func whitespaceCollapsesAsTheWebEditorLoadsIt() {
        #expect(InlineRun.plainText(for: text("  a \n\t b  ")) == "a b")
        #expect(InlineRun.plainText(for: [.text("a "), .element(InlineElement(mark: InlineMark(kind: .bold, tag: "strong"), content: text(" b"))), .text(" ")]) == "a b")
    }

    @Test func spaceAfterAHardBreakIsDropped() {
        #expect(InlineRun.plainText(for: [.text("a"), .hardBreak(attributes: []), .text(" b")]) == "a\nb")
    }

    @Test func nonBreakingSpacesStay() {
        #expect(InlineRun.plainText(for: text("\u{a0}a\u{a0}\u{a0}b\u{a0}")) == "\u{a0}a\u{a0}\u{a0}b\u{a0}")
    }

    @Test func runsCarryTheirMarksOutermostFirst() {
        let bold = InlineMark(kind: .bold, tag: "strong")
        let italic = InlineMark(kind: .italic, tag: "em")
        let runs = InlineRun.runs(for: [
            .text("plain "),
            .element(InlineElement(mark: bold, content: [.element(InlineElement(mark: italic, content: text("both")))])),
        ])
        #expect(runs == [InlineRun(text: "plain "), InlineRun(text: "both", marks: [bold, italic])])
    }

    @Test func hardBreakIsItsOwnRun() {
        let runs = InlineRun.runs(for: [.text("a"), .hardBreak(attributes: [])])
        #expect(runs.map(\.isHardBreak) == [false, true])
    }
}
