import CoreText
import Foundation
import Testing
@testable import YidhanCore

/// Paste (167-5), written where it should not fire first: nothing outside the v1 subset
/// reaches the note, whatever the pasteboard holds. The web's own results are the
/// `paste/` corpus cases, replayed in `EditorListCorpusTests`.
@Suite struct EditorPasteTests {
    /// Pastes `slice` into `html` at `selection` and returns what a save would store.
    static func pasted(_ slice: PasteSlice, into html: String = "<p>ab</p>", at selection: NSRange = NSRange(location: 1, length: 0)) throws -> String {
        let session = try EditorKit.session(html)
        session.engine.paste(slice, replacing: selection)
        session.contentDidChange()
        return NoteHTMLSerializer.serializeForSave(session.document)
    }

    /// What a save stores is editable and serializes back to the same bytes.
    static func expectEditable(_ saved: String, sourceLocation: SourceLocation = #_sourceLocation) {
        guard case .editable(let document) = FidelityGate.check(saved) else {
            Issue.record("not editable: \(saved)", sourceLocation: sourceLocation)
            return
        }
        #expect(Array(NoteHTMLSerializer.serialize(document).utf8) == Array(saved.utf8), sourceLocation: sourceLocation)
    }

    // MARK: Leaves only text

    @Test func aJavascriptLinkLeavesOnlyItsText() throws {
        let saved = try Self.pasted(.html(#"<a href="javascript:alert(1)">click</a>"#))
        #expect(saved == "<p>aclickb</p>")
    }

    /// A link keeps its target in the web's form; its own `target` and `rel` go (171-2).
    @Test func anHTTPSLinkKeepsItsTargetInTheWebsForm() throws {
        let saved = try Self.pasted(.html(#"<p><a href="https://example.com/" target="_blank" rel="noopener">site</a></p>"#))
        #expect(saved == #"<p>a<a target="_blank" rel="noopener noreferrer" href="https://example.com/">site</a>b</p>"#)
    }

    /// A target the iOS gate would refuse is not linked, so the note stays editable.
    @Test func aLinkTheGateWouldRefuseLeavesOnlyItsText() throws {
        #expect(try Self.pasted(.html(#"<a href="https://a.com/?x=&lt;b&gt;">x</a>"#)) == "<p>axb</p>")
        #expect(try Self.pasted(.html(#"<a href="data:text/html,x">x</a>"#)) == "<p>axb</p>")
        #expect(try Self.pasted(.html(#"<a href="  ">x</a>"#)) == "<p>axb</p>")
    }

    @Test func anImageLeavesNothing() throws {
        #expect(try Self.pasted(.html(#"<img src="https://example.com/a.png" alt="alt words">"#)) == "<p>ab</p>")
        #expect(PasteSlice.html(#"<img src="x.png">"#).isEmpty)
    }

    @Test func aTableLeavesItsCellText() throws {
        let saved = try Self.pasted(.html("<table><tr><th>h</th><td>c1</td></tr><tr><td><b>c2</b></td></tr></table>"))
        // The cells run together and join the paragraph, as on the web
        // (corpus `paste/htmlTableBecomesParagraphs`).
        #expect(saved == "<p>ahc1<strong>c2</strong>b</p>")
    }

    @Test func scriptAndStyleLeaveNothingOfTheirContent() throws {
        let saved = try Self.pasted(.html("<script>var secret = 1</script><style>p { color: red }</style><noscript>ns</noscript><template>tpl</template>x"))
        #expect(saved == "<p>axb</p>")
    }

    @Test func fontsColoursAndSizesLeaveOnlyText() throws {
        let saved = try Self.pasted(.html(#"<font face="Arial" color="red" size="7">big</font><span style="font-family: Georgia; color: #f00; font-size: 40px; background: yellow" class="c1" id="x" data-x="1">red</span>"#))
        #expect(saved == "<p>abigredb</p>")
    }

    @Test func alignmentAndClassesAreDropped() throws {
        let saved = try Self.pasted(.html(#"<p style="text-align:center" class="MsoNormal" dir="rtl">x</p>"#))
        #expect(saved == "<p>axb</p>")
    }

    @Test func emptyOrWhitespaceHTMLChangesNothing() throws {
        let session = try EditorKit.session("<p>abcd</p>")
        let caret = session.engine.paste(.html("  \n <span></span> "), replacing: NSRange(location: 1, length: 2))
        #expect(session.engine.string as String == "abcd")
        #expect(caret == 3)
    }

    // MARK: Property tests

    /// Random HTML from a vocabulary that holds everything a page or an app can put on
    /// the pasteboard. Every result, pasted anywhere into any v1 note, is a note the gate
    /// opens editable, with no element, attribute or text from outside the subset.
    @Test func generatedHTMLNeverLeavesTheSubset() throws {
        var random = SplitMix(seed: 0x1675)
        for round in 0..<400 {
            let html = PasteFuzz.html(&random, depth: 3)
            let slice = PasteSlice.html(html)
            try Self.checkAnywhere(slice, random: &random, label: "html #\(round): \(html)")
        }
    }

    @Test func generatedAttributedTextNeverLeavesTheSubset() throws {
        var random = SplitMix(seed: 0x5167)
        for round in 0..<300 {
            let text = PasteFuzz.attributed(&random)
            let slice = PasteSlice.attributed(text)
            try Self.checkAnywhere(slice, random: &random, label: "attributed #\(round): \(text.string.debugDescription)")
        }
    }

    @Test func generatedPlainTextAndMarkdownNeverLeaveTheSubset() throws {
        var random = SplitMix(seed: 0x7a5e)
        for round in 0..<300 {
            let text = PasteFuzz.plainText(&random)
            let slice = PasteSlice.pasteText(text, marks: random.next() % 2 == 0 ? [] : .bold)
            try Self.checkAnywhere(slice, random: &random, label: "text #\(round): \(text.debugDescription)")
        }
    }

    static let baseNotes = [
        "", "<p></p>", "<p>ab</p>", "<h1>Head</h1><p>x</p>", "<p><strong>bo</strong><em>it</em></p>",
        "<ul><li><p>one</p></li><li><p>two</p></li></ul><p></p>", "<ol><li><p>a</p></li></ol><p>b<br>c</p>",
        "<h3></h3><p>z</p>", "<ul><li><p></p></li></ul>",
    ]

    static func checkAnywhere(_ slice: PasteSlice, random: inout SplitMix, label: String) throws {
        let html = baseNotes[Int(random.next() % UInt64(baseNotes.count))]
        let session = try EditorKit.session(html)
        let length = session.engine.string.length
        let start = Int(random.next() % UInt64(length + 1))
        let end = start + Int(random.next() % UInt64(length - start + 1))
        session.engine.paste(slice, replacing: NSRange(location: start, length: random.next() % 3 == 0 ? end - start : 0))
        session.contentDidChange()
        let saved = NoteHTMLSerializer.serializeForSave(session.document)
        guard case .editable(let document) = FidelityGate.check(saved) else {
            Issue.record("not editable after \(label): \(saved)")
            return
        }
        #expect(Array(NoteHTMLSerializer.serialize(document).utf8) == Array(saved.utf8), "\(label)")
        // A checklist's own markup is the one place these tags and attributes may appear
        // (178-2). Take exactly that out, so anything else still counts.
        var scaffolding = saved
        for piece in [NoteHTMLSerializer.taskItemOpen(checked: true), NoteHTMLSerializer.taskItemOpen(checked: false), "<ul data-type=\"taskList\">", "</div></li>"] {
            scaffolding = scaffolding.replacingOccurrences(of: piece, with: "")
        }
        // So is a link in the one form the web writes, with a target its gate keeps (171-2).
        // The fidelity gate above has already opened it; take the markup out the same way.
        let linkOpen = try Regex(#"<a target="_blank" rel="noopener noreferrer" href="([^"]*)">"#)
        for match in scaffolding.matches(of: linkOpen) {
            let href = String(match.output[1].substring ?? "")
                .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&nbsp;", with: "\u{00A0}").replacingOccurrences(of: "&amp;", with: "&")
            if !LinkHref.isKeptByWeb(href) || href.lowercased().filter({ !$0.isWhitespace }).hasPrefix("javascript:") {
                Issue.record("a link the web would not keep after \(label): \(saved)")
            }
        }
        scaffolding = scaffolding.replacing(linkOpen, with: "").replacingOccurrences(of: "</a>", with: "")
        // So is an alignment, in the one form the web writes (171-4).
        for align in TextAlign.allCases {
            scaffolding = scaffolding.replacingOccurrences(of: " style=\"\(align.storedStyle)\"", with: "")
        }
        let lower = scaffolding.lowercased()
        for banned in PasteFuzz.banned where lower.contains(banned) {
            Issue.record("\(banned) reached the note after \(label): \(saved)")
        }
        for block in slice.blocks {
            // The editor's marks, and inline code only alone (171-1).
            for inline in block.inlines where !inline.marks.withoutLink.isSubset(of: [.bold, .italic, .underline, .strike, .code, .highlight])
                || (inline.marks.link.map { !LinkHref.isKeptByWeb($0) } ?? false)
                || (inline.marks.contains(.code) && inline.marks != .code) {
                Issue.record("a mark outside the subset: \(label)")
            }
        }
    }

    // MARK: Attributed text

    @Test func attributedTextKeepsTheEditorsMarksAndLinesOnly() throws {
        let text = NSMutableAttributedString()
        text.append(NSAttributedString(string: "plain ", attributes: [PasteSlice.fontKey: PasteFuzz.font(bold: false, italic: false)]))
        // A link's underline is the link's, not the text's: the link comes along, the
        // underline does not (171-2).
        text.append(NSAttributedString(string: "bold", attributes: [PasteSlice.fontKey: PasteFuzz.font(bold: true, italic: false), .link: URL(string: "https://example.com/")!, NSAttributedString.Key("NSUnderline"): 1]))
        text.append(NSAttributedString(string: "\nitalic\u{2028}next\u{FFFC}", attributes: [PasteSlice.fontKey: PasteFuzz.font(bold: false, italic: true), NSAttributedString.Key("NSUnderline"): 1]))
        text.append(NSAttributedString(string: " struck", attributes: [NSAttributedString.Key("NSStrikethrough"): 1, NSAttributedString.Key("NSBackgroundColor"): 1]))
        let saved = try Self.pasted(.attributed(text), into: "<p></p>", at: NSRange(location: 0, length: 0))
        #expect(saved == #"<p>plain <a target="_blank" rel="noopener noreferrer" href="https://example.com/"><strong>bold</strong></a></p><p><em><u>italic<br>next</u></em><s> struck</s></p>"#)
    }

    @Test func attributedListMarkersBecomeItems() throws {
        let text = NSAttributedString(string: "\t•\tone\n\t•\ttwo\n\t1.\tthree\nafter")
        let saved = try Self.pasted(.attributed(text), into: "<p></p>", at: NSRange(location: 0, length: 0))
        #expect(saved == "<ul><li><p>one</p></li><li><p>two</p></li></ul><ol><li><p>three</p></li></ol><p>after</p>")
    }

    // MARK: Plain text and Markdown

    @Test func plainTextTakesTheCaretsMarks() throws {
        let session = try EditorKit.session("<p><em>abcd</em></p>")
        let marks = session.engine.pasteContextMarks(at: NSRange(location: 2, length: 0))
        #expect(marks == .italic)
        session.engine.paste(.pasteText("x", marks: marks), replacing: NSRange(location: 2, length: 0))
        session.contentDidChange()
        #expect(NoteHTMLSerializer.serializeForSave(session.document) == "<p><em>abxcd</em></p>")
    }

    @Test func markdownIsRecognisedAsTheWebRecognisesIt() {
        #expect(PasteMarkdown.looksLikeMarkdown("# Title"))
        #expect(PasteMarkdown.looksLikeMarkdown("text\n- item"))
        #expect(PasteMarkdown.looksLikeMarkdown("a **b** c"))
        #expect(PasteMarkdown.looksLikeMarkdown("see [x](y)"))
        #expect(!PasteMarkdown.looksLikeMarkdown("an *em* word"))
        #expect(!PasteMarkdown.looksLikeMarkdown("just words"))
        #expect(!PasteMarkdown.looksLikeMarkdown("#hashtag"))
    }

    // MARK: Undo and the selection

    @Test func pastingOverASelectionAcrossBlocksJoinsThem() throws {
        let saved = try Self.pasted(.pasteText("X", marks: []), into: "<h2>abcd</h2><p>efgh</p>", at: NSRange(location: 2, length: 5))
        #expect(saved == "<h2>abXgh</h2><p></p>")
    }
}

// MARK: - Generators

/// A seeded random source, so a failure repeats.
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func pick<T>(_ items: [T]) -> T { items[Int(next() % UInt64(items.count))] }
}

enum PasteFuzz {
    /// Text that must never reach a stored note. The generators never put these words in
    /// text, so finding one means markup or hidden content got through.
    static let banned = [
        "<a", "href", "javascript", "<img", "<table", "<td", "<script", "<style", "style=",
        "class=", "<span", "<del", "<strike", "<div",
        "<font", "<h4", "<input", "<iframe", "<label", "data-", "hiddenscript", "hiddenstyle",
        "<sub", "<sup", "target=", "rel=", "<li data", "checked",
    ]

    static let words = ["alpha", "beta", "café", "cafe\u{301}", "👩‍💻", "a&b", "x<y", "\"q\"", "it's", "--", "...", "*s*", "__u__", "1.", "-", "#", "  ", "\u{00A0}", "\t"]

    static func text(_ random: inout SplitMix) -> String {
        (0..<Int(1 + random.next() % 3)).map { _ in random.pick(words) }.joined(separator: random.pick([" ", "", "\n", "  "]))
    }

    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
    }

    static func html(_ random: inout SplitMix, depth: Int) -> String {
        if depth == 0 { return escaped(text(&random)) }
        let children = (0..<Int(1 + random.next() % 3)).map { _ in html(&random, depth: depth - 1) }.joined()
        let wrappers: [(String) -> String] = [
            { "<p>\($0)</p>" }, { "<h1>\($0)</h1>" }, { "<h2>\($0)</h2>" }, { "<h5>\($0)</h5>" },
            { "<ul><li>\($0)</li><li>\($0)</li></ul>" }, { "<ol start=\"4\"><li><p>\($0)</p></li></ol>" },
            { "<b>\($0)</b>" }, { "<strong>\($0)</strong>" }, { "<i>\($0)</i>" }, { "<em>\($0)</em>" },
            { "<u>\($0)</u>" }, { "<s>\($0)</s>" }, { "<code>\($0)</code>" }, { "<mark>\($0)</mark>" },
            { "<a href=\"javascript:alert(1)\">\($0)</a>" }, { "<a href=\"https://example.com/\" target=\"_blank\">\($0)</a>" },
            { "<span style=\"font-family:Arial;color:red;font-size:30px;font-weight:700\">\($0)</span>" },
            { "<span style=\"font-style:italic\" class=\"k\">\($0)</span>" }, { "<b style=\"font-weight:normal\">\($0)</b>" },
            { "<font color=\"red\">\($0)</font>" }, { "\($0)<br>" }, { "\($0)<br>tail" },
            { "<table><tr><td>\($0)</td><td>cell</td></tr></table>" }, { "<blockquote><p>\($0)</p></blockquote>" },
            { "<pre><code>\($0)\n  more</code></pre>" }, { "<div class=\"x\">\($0)</div>" }, { "\($0)<hr>" },
            { "<img src=\"https://example.com/i.png\">\($0)" }, { "<script>hiddenscript()</script>\($0)" },
            { "<style>hiddenstyle {}</style>\($0)" }, { "<input type=\"checkbox\" checked>\($0)" },
            { "<iframe src=\"https://example.com/\"></iframe>\($0)" }, { "<ul data-type=\"taskList\"><li data-type=\"taskItem\" data-checked=\"true\"><label><input type=\"checkbox\"></label><div><p>\($0)</p></div></li></ul>" },
            { "<ul><li>\($0)<ul><li>nested</li></ul></li></ul>" }, { "<p style=\"text-align:right\">\($0)</p>" },
            { "<sub>\($0)</sub><sup>x</sup>" }, { "<meta charset=\"utf-8\">\($0)" }, { "<li>\($0)</li>" },
        ]
        return random.pick(wrappers)(children)
    }

    static func font(bold: Bool, italic: Bool) -> CTFont {
        let base = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
        var traits: CTFontSymbolicTraits = []
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        return CTFontCreateCopyWithSymbolicTraits(base, 14, nil, traits, [.traitBold, .traitItalic]) ?? base
    }

    static func attributed(_ random: inout SplitMix) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for _ in 0..<Int(1 + random.next() % 5) {
            var attributes: [NSAttributedString.Key: Any] = [PasteSlice.fontKey: font(bold: random.next() % 2 == 0, italic: random.next() % 3 == 0)]
            if random.next() % 3 == 0 { attributes[.link] = URL(string: "javascript:alert(1)")! }
            if random.next() % 3 == 0 { attributes[NSAttributedString.Key("NSUnderline")] = 1 }
            if random.next() % 3 == 0 { attributes[NSAttributedString.Key("NSColor")] = "red" }
            if random.next() % 4 == 0 { attributes[NSAttributedString.Key("NSAttachment")] = "file" }
            let piece = random.pick([text(&random), "\n", "\u{2028}", "\u{2029}", "\u{FFFC}", "\t•\titem\n", "\t2.\tnum\n", "\r\n"])
            result.append(NSAttributedString(string: piece, attributes: attributes))
        }
        return result
    }

    static func plainText(_ random: inout SplitMix) -> String {
        let lines = [
            "# Heading", "## Two", "#### Four", "- item", "* star", "1. one", "> quote", "---", "```\ncode\n```",
            "**bold** and *it*", "~~gone~~", "`code`", "[link](https://example.com/)", "- [x] task",
            "<p>raw</p>", "<blockquote>raw quote</blockquote>", "<script>visible()</script>",
            "https://example.com/", "plain words", "", "a_b_c", "\"quoted\" -- it's ...",
        ]
        return (0..<Int(1 + random.next() % 5)).map { _ in random.pick(lines) }.joined(separator: random.pick(["\n", "\n\n", "\r\n"]))
    }
}

extension EditorPasteTests {
    /// Review finding (PR 346): rich text holding only an attachment pastes nothing, so a
    /// selection it is pasted over stays.
    @Test func anAttachmentOnlyRichPasteLeavesTheSelection() throws {
        #expect(PasteSlice.attributed(NSAttributedString(string: "\u{FFFC}")).isEmpty)
        #expect(PasteSlice.attributed(NSAttributedString(string: "\u{FFFC}\u{FFFC}")).isEmpty)
        let session = try EditorKit.session("<p>abcd</p>")
        let slice = PasteSlice.attributed(NSAttributedString(string: "\u{FFFC}"))
        if !slice.isEmpty { session.engine.paste(slice, replacing: NSRange(location: 1, length: 2)) }
        #expect(session.engine.string as String == "abcd")
        // A line break beside the attachment is still a paste of an empty paragraph.
        #expect(!PasteSlice.attributed(NSAttributedString(string: "\u{FFFC}\nx")).isEmpty)
    }
}

/// Second review (PR 346): pasteboard content never traps, and blank HTML falls
/// through to the text.
@Suite struct EditorPasteHostileInputTests {
    @Test func aPastedFencePlaceholderNeverTraps() {
        // Out of range, and too many digits for an Int. The web writes `undefined`.
        for index in ["5", "99999999999999999999999999"] {
            let text = "# Title\n\nsee \u{E000}FENCE\(index)\u{E000} here"
            #expect(PasteMarkdown.looksLikeMarkdown(text))
            let html = PasteMarkdown.html(from: text)
            #expect(html.contains("undefined"), "\(html)")
            #expect(!PasteSlice.pasteText(text, marks: []).isEmpty)
        }
        // In range with a real fence, it is the web's behaviour too: the fence's block.
        let real = "```\ncode\n```\n\n# T \u{E000}FENCE0\u{E000}"
        _ = PasteSlice.pasteText(real, marks: [])
    }

    /// Nesting past SwiftSoup's 512-element limit is unreadable: nil, so the app
    /// pastes the text. Below it, past the reader's own depth limit, the text is kept.
    @Test func deeplyNestedHTMLNeverRunsTheStackOut() throws {
        let tooDeep = String(repeating: "<b>", count: 20_000) + "deep"
        #expect(PasteSlice.htmlIfReadable(tooDeep) == nil)
        #expect(PasteSlice.html(tooDeep).isEmpty)
        let depth = 240
        let html = String(repeating: "<span><b>", count: depth) + "deep" + String(repeating: "</b></span>", count: depth)
        let slice = PasteSlice.html(html)
        let saved = try EditorPasteTests.pasted(slice)
        #expect(saved.contains("deep"), "\(saved.prefix(200)) blocks=\(slice.blocks.count)")
        EditorPasteTests.expectEditable(saved)
    }

    @Test func manySiblingsPasteQuickly() throws {
        let html = String(repeating: "<b>x</b>", count: 50_000)
        let start = Date()
        let slice = PasteSlice.html(html)
        #expect(Date().timeIntervalSince(start) < 5)
        #expect(!slice.isEmpty)
    }

    @Test func blankHTMLIsTreatedAsAbsent() {
        #expect(PasteSlice.isBlankHTML(""))
        #expect(PasteSlice.isBlankHTML(" \n\t\u{A0}\u{FEFF}"))
        #expect(!PasteSlice.isBlankHTML("<p></p>"))
        #expect(!PasteSlice.isBlankHTML(" x "))
    }
}
