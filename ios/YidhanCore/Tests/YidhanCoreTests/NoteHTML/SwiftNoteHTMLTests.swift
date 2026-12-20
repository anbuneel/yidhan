import Foundation
import Testing
@testable import YidhanCore

/// Writes `swift-note-html.json`: documents built in the editable model and saved with
/// `serializeForSave`, for the web to load. `src/components/noteHtmlContract.test.tsx`
/// loads each one in the real editor and fails if Tiptap changes a byte or emits an
/// update, so a note iOS saves is one the web opens without rewriting.
///
/// The file is committed. `swiftNoteHTMLFileIsCurrent` fails when it no longer matches
/// what this code writes. To rewrite it:
///
///     YIDHAN_WRITE_SWIFT_NOTE_HTML=1 swift test --filter swiftNoteHTMLFileIsCurrent
///
/// Every document is synthetic.
enum SwiftNoteHTML {
    static let url = Fixtures.directory.appendingPathComponent("swift-note-html.json")

    private static func p(_ content: EditableInline...) -> EditableBlock { .paragraph(content) }
    private static func t(_ text: String, _ marks: EditableMarks = []) -> EditableInline { .text(text, marks) }
    private static func item(_ content: EditableInline...) -> EditableListItem { EditableListItem(content: content) }
    private static let br = EditableInline.hardBreak([])
    private static let b = EditableMarks.bold
    private static let i = EditableMarks.italic
    private static let bi: EditableMarks = [.bold, .italic]

    /// Documents as the editor would build them, including untidy ones the save rules
    /// must settle.
    static var built: [(name: String, document: EditableDocument)] {
        var cases: [(String, [EditableBlock])] = [
            ("blocks/paragraph", [p(t("A paragraph."))]),
            ("blocks/emptyDocument", []),
            ("blocks/oneEmptyParagraph", [p()]),
            ("blocks/emptyParagraphs", [p(t("a")), p(), p(), p(t("b"))]),
            ("blocks/headings", [.heading(.one, [t("One")]), .heading(.two, [t("Two")]), .heading(.three, [t("Three")]), p(t("body"))]),
            ("trailing/endsInHeading", [p(t("a")), .heading(.two, [t("end")])]),
            ("trailing/endsInEmptyHeading", [p(t("a")), .heading(.one, [])]),
            ("trailing/endsInBulletList", [.bulletList([item(t("one")), item(t("two"))])]),
            ("trailing/endsInOrderedList", [.orderedList([item(t("one")), item(t("two")), item(t("three"))])]),
            ("trailing/endsInEmptyItem", [.bulletList([item(t("a")), item()])]),
            ("trailing/onlyHeading", [.heading(.three, [t("alone")])]),
            ("lists/adjacent", [.bulletList([item(t("a"))]), .bulletList([item(t("b"))]), .orderedList([item(t("c"))]), p()]),
            ("lists/emptyItems", [.orderedList([item(), item(t("b")), item()]), p()]),
            ("lists/marksAndBreaks", [.bulletList([item(t("a", b), br, t("b", i)), item(t("both", bi))]), p()]),
            ("lists/twelveItems", [.orderedList((1...12).map { EditableListItem(content: [t("Item \($0)")]) }), p()]),
            ("breaks/middle", [p(t("a"), br, t("b"))]),
            ("breaks/trailing", [p(t("a"), br)]),
            ("breaks/leading", [p(br, t("a"))]),
            ("breaks/only", [p(br)]),
            ("breaks/double", [p(t("a"), br, br, t("b"))]),
            ("breaks/inHeading", [.heading(.one, [t("a"), br, t("b")]), p()]),
            ("marks/bold", [p(t("bold", b))]),
            ("marks/italic", [p(t("italic", i))]),
            ("marks/both", [p(t("both", bi))]),
            ("marks/overlapping", [p(t("a", b), t("b", bi), t("c", i), t("d"))]),
            ("marks/italicAroundBold", [p(t("a", i), t("b", bi), t("c", i))]),
            ("marks/acrossBreak", [p(t("a", i), .hardBreak(i), t("b", i))]),
            ("marks/breakInsideBoth", [p(t("a", bi), .hardBreak(bi), t("b", bi))]),
            ("marks/breakWithDifferentMarks", [p(t("a", b), .hardBreak(i), t("b"))]),
            ("marks/markedBreakOnly", [p(.hardBreak(b))]),
            ("marks/splitRunsJoined", [p(t("a", b), t("b", b), t("", i), t("c"))]),
            ("marks/inHeading", [.heading(.two, [t("a", b), t(" "), t("b", i)]), p()]),
            // Underline, strike, inline code and highlight (171-1).
            ("marks/underline", [p(t("a"), t("u", .underline), t("b"))]),
            ("marks/strike", [p(t("s", .strike))]),
            ("marks/code", [p(t("a "), t("x < y && \"q\"", .code), t(" b"))]),
            ("marks/highlight", [p(t("h", .highlight))]),
            ("marks/allButCodeNested", [p(t("a", [.bold, .italic, .strike, .underline, .highlight]), t("b", [.underline, .highlight]), t("c", .highlight))]),
            ("marks/codeTakesNoOtherMark", [p(t("a", [.code, .bold]), t("b", .code))]),
            ("marks/codeAcrossBreak", [p(t("a", .code), .hardBreak([.code, .italic]), t("b", .code))]),
            ("marks/highlightAcrossBreak", [p(t("a", .highlight), .hardBreak(.highlight), t("b", .highlight))]),
            ("marks/newMarksInHeadingAndItem", [.heading(.one, [t("h", [.underline, .strike])]), .bulletList([item(t("c", .code), t(" "), t("m", .highlight))]), p()]),
            ("marks/unicodeInMarks", [p(t("caf\u{E9}", .code), t(" cafe\u{301}", .underline), t(" \u{1F468}\u{200D}\u{1F469}", .highlight))]),
            ("text/entities", [p(t("Fish & chips <3 > 2 \"quotes\" 'single'"))]),
            ("text/typedNoBreakSpace", [p(t("a\u{A0}b\u{A0}\u{A0}c"))]),
            ("text/markupAsText", [p(t("<script>alert(1)</script> &amp;"))]),
            ("unicode/composed", [p(t("caf\u{E9}"))]),
            ("unicode/decomposed", [p(t("cafe\u{301}"))]),
            ("unicode/both", [p(t("caf\u{E9} cafe\u{301}"))]),
            ("unicode/emoji", [p(t("\u{1F44D}\u{1F3FD} \u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} \u{1F1EE}\u{1F1F3}"))]),
            ("unicode/rightToLeft", [p(t("\u{5E9}\u{5DC}\u{5D5}\u{5DD} \u{645}\u{631}\u{62D}\u{628}\u{627}", b)), .orderedList([item(t("\u{5D0}\u{5D7}\u{5D3}"))]), p()]),
            ("unicode/tamilAndCjk", [p(t("\u{BAE}\u{BBF}\u{BA4}\u{BCD}\u{BA4}\u{BBF}\u{BB1}\u{BA9}\u{BCD} \u{65E5}\u{672C}\u{8A9E}"))]),
            ("unicode/zeroWidth", [p(t("a\u{200B}b\u{200D}c\u{FEFF}d"))]),
            ("spaces/double", [p(t("a  b"))]),
            ("spaces/triple", [p(t("a   b"))]),
            ("spaces/leading", [p(t(" a"))]),
            ("spaces/trailing", [p(t("a "))]),
            ("spaces/trailingTwo", [p(t("a  "))]),
            ("spaces/only", [p(t("   "))]),
            ("spaces/beforeBreak", [p(t("a "), br, t("b"))]),
            ("spaces/afterBreak", [p(t("a"), br, t(" b"))]),
            ("spaces/aroundBreak", [p(t("a  "), br, t("  b"))]),
            ("spaces/afterMarkedBreak", [p(t("a", b), .hardBreak(b), t(" b"))]),
            ("spaces/acrossMarks", [p(t("a ", b), t(" b"), t(" ", i))]),
            ("spaces/tabsAndNewlines", [p(t("a\tb\nc\r\nd\u{0C}e"))]),
            ("spaces/lineSeparators", [p(t("a\u{2028}b\u{2029}c"))]),
            ("spaces/noBreakThenSpace", [p(t("a\u{A0} b \u{A0}c"))]),
            ("spaces/inHeadingAndItem", [.heading(.one, [t(" h  ")]), .bulletList([item(t("  x  "))]), p()]),
            // What list edits make (167-4).
            ("lists/splitAroundParagraph", [.orderedList([item(t("a"))]), p(), .orderedList([item(t("c"))]), p()]),
            ("lists/sameKindTouching", [.orderedList([item(t("a"))]), .orderedList([item(t("b"))]), p()]),
            ("lists/headingBetween", [.bulletList([item(t("a"))]), .heading(.one, [t("b")]), .bulletList([item(t("c"))]), p()]),
            ("lists/onlyEmptyItem", [.bulletList([item()]), p()]),
            ("lists/emptyOrderedFirst", [.orderedList([item(), item(t("b"))]), p()]),
            ("lists/itemWithOnlyABreak", [.bulletList([item(br)]), p()]),
            ("lists/itemEndingInABreak", [.bulletList([item(t("ab"), br)]), p()]),
            ("lists/boldItemStartingWithABreak", [.bulletList([item(t("a", b)), item(.hardBreak(b), t("b", b))]), p()]),
            ("lists/hundredAndOneItems", [.orderedList((1...101).map { EditableListItem(content: [t("Item \($0)")]) }), p()]),
            ("lists/leadingSpaceInItem", [.orderedList([item(t(" a")), item(t("b "))]), p()]),
        ]
        var long: [EditableBlock] = []
        for section in 1...20 {
            long.append(.heading(.two, [t("Section \(section)")]))
            long.append(p(t("Paragraph \(section) with "), t("bold", b), t(" and "), t("italic", i), t(" text,"), br, t("and a hard break.")))
            long.append(.bulletList([item(t("Point \(section).1")), item(t("Point \(section).2"))]))
            long.append(.orderedList([item(t("Step one")), item(t("Step two"))]))
        }
        cases.append(("blocks/long", long))
        return cases.map { ($0.0, EditableDocument(blocks: $0.1)) }
    }

    /// Documents made by driving the editor's engine (167-3): what its edits produce,
    /// so the web checks the editor's output and not only hand-built models.
    static var edited: [(name: String, document: EditableDocument)] {
        func edit(_ name: String, _ html: String, _ body: (EditorSession) -> Void) -> (String, EditableDocument) {
            guard case .editable(let note) = FidelityGate.open(html) else { fatalError("\(name): \(html) is not editable") }
            let session = EditorSession(note: note, storage: NSMutableAttributedString())
            body(session)
            session.contentDidChange()
            return (name, session.document)
        }
        func at(_ text: String, _ session: EditorSession) -> Int { EditorKit.location(of: text, in: session) }
        let caret = { (location: Int) in NSRange(location: location, length: 0) }
        return [
            edit("edited/returnAtEndOfBoldThenTyped", "<p><strong>bold</strong></p>") { s in
                EditorKit.type("x", at: s.engine.insertParagraphBreak(replacing: caret(4)), in: s)
            },
            edit("edited/returnAtEndOfHeadingThenTyped", "<h1>Title</h1>") { s in
                EditorKit.type("body", at: s.engine.insertParagraphBreak(replacing: caret(5)), in: s)
            },
            edit("edited/returnInsideHeading", "<h3>TitleTwo</h3>") { s in
                s.engine.insertParagraphBreak(replacing: caret(5))
            },
            edit("edited/returnAtStartOfParagraph", "<p>abc</p>") { s in
                s.engine.insertParagraphBreak(replacing: caret(0))
            },
            edit("edited/emptiedLastHeading", "<p>a</p><h1>b</h1>") { s in
                EditorKit.deleteBackward(at: 3, in: s)
            },
            edit("edited/emptyHeadingInTheMiddle", "<p>a</p><p></p><p>b</p>") { s in
                s.engine.setTextBlock(.heading(.two), for: caret(2))
            },
            edit("edited/headingCommandOverThreeBlocks", "<p>aa</p><p>bb</p><p>cc</p><p>dd</p>") { s in
                s.engine.setTextBlock(.heading(.three), for: NSRange(location: 1, length: at("cc", s) + 1 - 1))
            },
            edit("edited/headingFromMarkedParagraph", "<p>a <em>b</em> <strong>c</strong></p>") { s in
                s.engine.setTextBlock(.heading(.one), for: caret(0))
            },
            edit("edited/paragraphFromHeading", "<h2>Back to body</h2><p>x</p>") { s in
                s.engine.setTextBlock(.paragraph, for: caret(0))
            },
            edit("edited/hardBreakInBoldHeading", "<h2><strong>ab</strong></h2>") { s in
                s.engine.insertHardBreak(replacing: caret(1))
            },
            edit("edited/hardBreakAtEndOfParagraph", "<p>end</p><p>next</p>") { s in
                s.engine.insertHardBreak(replacing: caret(3))
            },
            edit("edited/boldAcrossParagraphs", "<p>one</p><h2>two</h2>") { s in
                s.engine.toggleMark(.bold, at: NSRange(location: 1, length: 5))
            },
            edit("edited/italicInsideBold", "<p><strong>abc</strong></p>") { s in
                s.engine.toggleMark(.italic, at: NSRange(location: 1, length: 1))
            },
            edit("edited/boldOverAHardBreak", "<p>a<br>b</p>") { s in
                s.engine.toggleMark(.bold, at: NSRange(location: 0, length: 3))
            },
            edit("edited/boldRemovedFromMiddle", "<p><strong>abcde</strong></p>") { s in
                s.engine.toggleMark(.bold, at: NSRange(location: 2, length: 1))
            },
            edit("edited/boldWithCaretThenTyped", "<p>ab</p>") { s in
                s.engine.toggleMark(.bold, at: caret(1))
                EditorKit.type("XY", at: 1, in: s)
            },
            edit("edited/returnInListItem", "<ul><li><p>onetwo</p></li></ul><p></p>") { s in
                s.engine.insertParagraphBreak(replacing: caret(3))
            },
            edit("edited/returnTwiceInOrderedItem", "<ol><li><p>onetwo</p></li></ol><p></p>") { s in
                let next = s.engine.insertParagraphBreak(replacing: caret(3))
                s.engine.insertParagraphBreak(replacing: caret(next - 1))
            },
            edit("edited/typedInListItem", "<ol><li><p>one</p></li><li><p>two</p></li></ol>") { s in
                EditorKit.type("!", at: 3, in: s)
            },
            edit("edited/joinedItemIntoParagraph", "<p>intro</p><ul><li><p>item</p></li><li><p>next</p></li></ul><p></p>") { s in
                s.engine.replace(NSRange(location: at("item", s) - 1, length: 1), with: "", marks: [])
            },
            edit("edited/emptiedLastListItem", "<ul><li><p>a</p></li><li><p>b</p></li></ul>") { s in
                EditorKit.deleteBackward(at: 3, in: s)
            },
            edit("edited/paragraphEditBesideLists", "<p>intro</p><ul><li><p>one</p></li><li><p><strong>two</strong><br>more</p></li><li><p></p></li></ul><ol><li><p>first</p></li></ol><ul><li><p>adjacent</p></li></ul><p>outro</p>") { s in
                EditorKit.type(" more", at: 5, in: s)
            },
            edit("edited/unicodeKeptBesideAnEdit", "<p>caf\u{E9} cafe\u{301}</p><p>\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} \u{1F1EE}\u{1F1F3} \u{1F44D}\u{1F3FD}</p><p>edit here</p>") { s in
                EditorKit.type("x", at: at("here", s), in: s)
            },
            edit("edited/loadedDoubleSpaceThenTyped", "<p>a  b</p>") { s in
                EditorKit.type("c", at: 4, in: s)
            },
            edit("edited/typedIntoEmptyNote", "") { s in
                EditorKit.type("first words", at: 0, in: s)
            },
            edit("edited/everythingDeleted", "<h1>gone</h1>") { s in
                s.engine.replace(NSRange(location: 0, length: 4), with: "", marks: [])
            },
            edit("edited/spacesTypedAtEdges", "<p>mid</p>") { s in
                EditorKit.type("  ", at: 3, in: s)
                EditorKit.type(" ", at: 0, in: s)
            },
        ]
    }

    /// Every list edit in the web corpus, as iOS makes it (167-4): what each key and
    /// command leaves, so the web loads exactly those documents.
    static var listEdited: [(name: String, document: EditableDocument)] {
        WebNoteCorpus.loaded.cases.filter { $0.source == "edit" }.map { entry in
            guard let driver = try? EditorDriver(entry.stored), let steps = entry.steps else {
                fatalError("\(entry.name) did not open")
            }
            for step in steps { driver.run(step) }
            return ("listEdit/\(entry.name)", driver.session.document)
        }
    }

    /// Every editable web corpus case, opened and saved unedited.
    static var reopened: [(name: String, document: EditableDocument)] {
        WebNoteCorpus.loaded.cases.compactMap { entry in
            guard case .editable(let document) = FidelityGate.check(entry.stored) else { return nil }
            return ("corpus/\(entry.name)", document)
        }
    }

    static func build() -> [(name: String, html: String)] {
        (built + edited + listEdited + reopened).map { ($0.name, NoteHTMLSerializer.serializeForSave($0.document)) }
    }

    /// Plain JSON with every non-ASCII UTF-16 unit escaped, so composed and decomposed
    /// text are visibly different in the file and no tool can renormalise them.
    static func serialize(_ entries: [(name: String, html: String)]) -> String {
        var out = "{\n  \"about\": [\n"
        out += "    \(jsonString("Written by the Swift tests. Do not edit: run YIDHAN_WRITE_SWIFT_NOTE_HTML=1 swift test --filter swiftNoteHTMLFileIsCurrent")),\n"
        out += "    \(jsonString("Every document is synthetic. No real note content."))\n"
        out += "  ],\n  \"cases\": [\n"
        out += entries.map { entry in
            "    {\n      \"name\": \(jsonString(entry.name)),\n      \"html\": \(jsonString(entry.html)),\n      \"htmlUtf8Hex\": \(jsonString(Data(entry.html.utf8).hex))\n    }"
        }.joined(separator: ",\n")
        out += "\n  ]\n}\n"
        return out
    }

    private static func jsonString(_ value: String) -> String {
        var out = "\""
        for unit in value.utf16 {
            switch unit {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x20..<0x7F: out.unicodeScalars.append(Unicode.Scalar(UInt8(unit)))
            default:
                let digits = String(unit, radix: 16)
                out += "\\u" + String(repeating: "0", count: 4 - digits.count) + digits
            }
        }
        return out + "\""
    }
}

@Suite struct SwiftNoteHTMLTests {
    @Test func swiftNoteHTMLFileIsCurrent() throws {
        let fresh = SwiftNoteHTML.serialize(SwiftNoteHTML.build())
        if ProcessInfo.processInfo.environment["YIDHAN_WRITE_SWIFT_NOTE_HTML"] == "1" {
            try Data(fresh.utf8).write(to: SwiftNoteHTML.url)
            print("Wrote \(SwiftNoteHTML.url.path)")
            return
        }
        let committed = (try? Data(contentsOf: SwiftNoteHTML.url)) ?? Data()
        #expect(committed == Data(fresh.utf8), "swift-note-html.json is stale. Run: YIDHAN_WRITE_SWIFT_NOTE_HTML=1 swift test --filter swiftNoteHTMLFileIsCurrent")
    }

    @Test func namesAreUnique() {
        let names = SwiftNoteHTML.build().map(\.name)
        #expect(Set(names).count == names.count)
    }

    /// What iOS saves, iOS opens again as editable, with the same bytes.
    @Test func everySavedDocumentReopensEditableAndUnchanged() {
        for entry in SwiftNoteHTML.build() {
            guard case .editable(let document) = FidelityGate.check(entry.html) else {
                Issue.record("\(entry.name) does not reopen editable: \(entry.html)")
                continue
            }
            #expect(NoteHTMLSerializer.serializeForSave(document).utf8.elementsEqual(entry.html.utf8), "\(entry.name)")
        }
    }

    @Test func everySavedDocumentEndsInAParagraph() {
        for entry in SwiftNoteHTML.build() {
            #expect(entry.html.hasSuffix("</p>") && !entry.html.hasSuffix("</p></li></ul>") && !entry.html.hasSuffix("</p></li></ol>"), "\(entry.name)")
        }
    }

    @Test func composedAndDecomposedAreWrittenApart() {
        let byName = Dictionary(uniqueKeysWithValues: SwiftNoteHTML.build().map { ($0.name, $0.html) })
        let composed = byName["unicode/composed"]
        let decomposed = byName["unicode/decomposed"]
        #expect(composed.map { Array($0.utf8) } == Array("<p>caf\u{E9}</p>".utf8))
        #expect(decomposed.map { Array($0.utf8) } == Array("<p>cafe\u{301}</p>".utf8))
    }
}
