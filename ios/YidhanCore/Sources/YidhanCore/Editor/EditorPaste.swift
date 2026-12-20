import Foundation

// Paste and drop (milestone 167, session 5).
//
// Whatever the pasteboard holds is turned into a `PasteSlice` first: v1 blocks with text
// and hard breaks in bold and italic, nothing else. Fonts, colours, sizes, links, images,
// tables and attributes have no place in a slice, so they cannot reach the note. The
// readers are `PasteSlice.html`, `PasteSlice.plainText` and `PasteMarkdown`.
//
// The reference for every rule is what the web stores after the same paste.
// `scripts/note-html-corpus.mjs` records it (the `paste/` cases in `web-note-html.json`)
// by pasting into the web editor itself, and `EditorListCorpusTests` replays each case
// here. Where iOS differs, the case says why.

/// What a paste puts into the note: v1 blocks, one paragraph each, in order.
public struct PasteSlice: Equatable, Sendable {
    public struct Block: Equatable, Sendable {
        /// A paragraph, a heading, a list item, a code block or a rule. A list's, quote's
        /// or code block's number only keeps two of them in the slice apart; the paste
        /// gives each a fresh number.
        public var kind: EditorBlockKind
        /// A code block's text is one `.text` holding its lines, `\n` between them. A
        /// rule has none.
        public var inlines: [EditableInline]
        /// The quotes the block is in, outermost first (171-3).
        public var quotes: [Int]
        /// The block's own alignment, as the web's TextAlign reads it from pasted HTML
        /// (171-4). The first block joins the paragraph at the caret and takes its
        /// alignment instead, as it takes its kind.
        public var align: TextAlign?

        public init(kind: EditorBlockKind, inlines: [EditableInline], quotes: [Int] = [], align: TextAlign? = nil) {
            self.kind = kind
            self.inlines = inlines
            self.quotes = quotes
            self.align = align
        }
    }

    public var blocks: [Block]
    /// The pasted text as the web's link-on-paste reads it (`pasteHandler` in Tiptap's
    /// Link): every block's text run together, before any paste rule. Nil for a Markdown
    /// paste, which the web handles before that plugin sees it (171-2).
    public var linkOnPasteText: String?
    /// The clipboard's text as it was, for a paste into a code block, which takes text
    /// only (ProseMirror reads `text/plain` there). Nil for HTML: the paste then uses the
    /// slice's own text.
    public var plainText: String?

    public init(blocks: [Block], linkOnPasteText: String? = nil, plainText: String? = nil) {
        self.blocks = blocks
        self.linkOnPasteText = linkOnPasteText
        self.plainText = plainText
    }

    /// Two slices are equal when they paste the same blocks.
    public static func == (lhs: PasteSlice, rhs: PasteSlice) -> Bool { lhs.blocks == rhs.blocks }

    /// `linkOnPasteText` for these blocks: their text, a hard break as `\n`.
    var textContent: String {
        blocks.map { block in
            block.inlines.map { inline in
                switch inline {
                case .text(let text, _): text
                case .hardBreak: "\n"
                }
            }.joined()
        }.joined()
    }

    /// The slice as code text: its blocks one per line, a hard break a line break, a
    /// rule left out (171-3).
    var codeText: String {
        blocks.filter { !$0.kind.isRule }.map { block in
            block.inlines.map { inline in
                switch inline {
                case .text(let text, _): text
                case .hardBreak: "\n"
                }
            }.joined()
        }.joined(separator: "\n")
    }

    /// This slice with `linkOnPasteText` set from its own text.
    func readingLinkOnPaste() -> PasteSlice {
        var slice = self
        slice.linkOnPasteText = textContent
        return slice
    }

    /// Nothing to paste: no block, or only an image or a file, which v1 drops.
    public var isEmpty: Bool { blocks.isEmpty }
}

extension EditorEngine {
    /// Pastes a slice over a selection, as ProseMirror's `replaceSelection` does inside
    /// the v1 subset. Returns the caret, after the pasted text. One call is one edit.
    ///
    /// - A selection goes first, and what it joins keeps the kind of the paragraph where
    ///   it starts (`replace`).
    /// - One block: its text goes in at the caret, in its own marks. At the start of a
    ///   paragraph (empty or not) a heading or list item makes the paragraph that kind.
    /// - Several blocks: the first block's text joins the paragraph at the caret, and the
    ///   rest of that paragraph moves to the end of the last block. The paragraph keeps
    ///   its kind, except at its start, where it takes the first block's kind. Blocks in
    ///   between keep their own kinds.
    /// - In a list item every block becomes an item of that list. The web puts a pasted
    ///   paragraph or heading inside the item as a second paragraph, which v1 cannot hold
    ///   (`outsideSubset` in the corpus); pasted list items join the list on both. In a
    ///   checklist the new items are unticked, unless they were pasted as ticked task items.
    /// - Pasted task items keep their ticks (178-2).
    /// - An empty slice changes nothing, not even the selection.
    @discardableResult
    public func paste(_ slice: PasteSlice, replacing selection: NSRange) -> Int {
        NSMaxRange(pasteKeepingSelection(slice, replacing: selection))
    }

    /// `paste`, returning the selection to show after it: the caret after the pasted
    /// content, or, when a link pasted over a selection links it, that selection, still
    /// selected, as the web's `setMark` leaves it. Typing then replaces the label.
    @discardableResult
    public func pasteKeepingSelection(_ slice: PasteSlice, replacing selection: NSRange) -> NSRange {
        let range = EditorText.graphemeAligned(selection, in: string)
        guard !slice.isEmpty else { return NSRange(location: NSMaxRange(range), length: 0) }
        if let href = linkOnPaste(slice, over: range) {
            // A link pasted over a selection links the selection and keeps its text.
            setLink(href, over: range)
            return range
        }
        return NSRange(location: pasteSlice(slice, over: range), length: 0)
    }

    private func pasteSlice(_ slice: PasteSlice, over range: NSRange) -> Int {
        storage.beginEditing()
        defer { storage.endEditing() }
        var caret = range.length > 0 ? replace(range, with: "", marks: []) : range.location
        pending = nil
        smartRuleUndo = nil

        var target = paragraph(at: caret)
        // A rule with the caret on it is selected: the paste replaces it (171-3).
        if blockKind(of: target).isRule {
            storage.deleteCharacters(in: target.content)
            setBlock(.paragraph, quotes: quotes(of: target), of: paragraph(at: target.content.location))
            caret = target.content.location
            target = paragraph(at: caret)
        }
        let targetKind = blockKind(of: target)
        let targetQuotes = quotes(of: target)
        let targetAlign = align(of: target)
        // A code block takes text only: the clipboard's text, its lines as code lines.
        if targetKind.isCode {
            return replace(NSRange(location: caret, length: 0), with: Self.codeLineBreaks(slice.plainText ?? slice.codeText), marks: [])
        }
        let atStart = caret == target.content.location && !targetKind.isListItem && targetKind == .paragraph
        var blocks = slice.blocks
        // The text before the caret stays before a rule, and the text after it after.
        if blocks[0].kind.isRule, !atStart { blocks.insert(PasteSlice.Block(kind: .paragraph, inlines: []), at: 0) }
        if blocks[blocks.count - 1].kind.isRule { blocks.append(PasteSlice.Block(kind: .paragraph, inlines: [])) }
        // The item the caret is in, if any: its first paragraph or a block after it.
        let itemLevels = targetKind.listPath?.levels ?? targetKind.itemLevels
        let listFirst = blocks[0].kind.isListItem
        var leftList = false

        // Each list, quote and code block of the slice gets one fresh number; in a list
        // item, everything joins it.
        var numbers: [Int: Int] = [:]
        func fresh(_ number: Int) -> Int {
            if let known = numbers[number] { return known }
            let made = newListNumber()
            numbers[number] = made
            return made
        }
        func mapped(_ level: EditorListLevel) -> EditorListLevel {
            EditorListLevel(kind: level.kind, number: fresh(level.number))
        }
        /// A block inside a pasted item, with a fresh number for its code block.
        func freshLeaf(_ leaf: EditorBlockKind) -> EditorBlockKind {
            leaf.codeNumber.map { .codeBlock(fresh($0)) } ?? leaf
        }
        func kind(for block: PasteSlice.Block) -> EditorBlockKind {
            if let itemLevels { return kindInItem(block, itemLevels) }
            // A paragraph inside a pasted item stays in it (171-4). When the item joined
            // the paragraph at the caret, `repairNesting` takes it out again, as the web
            // does.
            if case .inItem(let levels, let leaf) = block.kind { return .inItem(levels: levels.map(mapped), leaf: freshLeaf(leaf)) }
            if let code = block.kind.codeNumber { return .codeBlock(fresh(code)) }
            guard let listKind = block.kind.listKind, let number = block.kind.listNumber else { return block.kind }
            let made = fresh(number)
            return listKind == .task ? .taskItem(list: made, checked: block.kind.isChecked) : listKind.item(list: made)
        }
        // Into an item (171-4), as ProseMirror fits the slice there. A slice that starts
        // with a list: its items are items of the item's list, and what follows the list
        // goes after that list. Otherwise every block after the first goes inside the
        // item, a list as a list nested in it.
        func kindInItem(_ block: PasteSlice.Block, _ levels: [EditorListLevel]) -> EditorBlockKind {
            let leaf: EditorBlockKind = block.kind.codeNumber.map { .codeBlock(fresh($0)) } ?? block.kind
            if listFirst {
                if block.kind.isListItem, !leftList {
                    var path = EditorListPath(levels)
                    path.checked = path.isTaskItem && block.kind.isChecked
                    return .listItem(path)
                }
                if block.kind.isInItem, !leftList { return .inItem(levels: levels, leaf: freshLeaf(block.kind.leafKind)) }
                leftList = true
                if case .inItem(let sliceLevels, let leaf) = block.kind {
                    return .inItem(levels: Array(levels.dropLast()) + sliceLevels.map(mapped), leaf: freshLeaf(leaf))
                }
                if let listKind = block.kind.listKind, let number = block.kind.listNumber {
                    let level = EditorListLevel(kind: listKind, number: fresh(number))
                    return .listItem(EditorListPath(Array(levels.dropLast()) + [level], checked: block.kind.isChecked))
                }
                return levels.count == 1 ? leaf : .inItem(levels: Array(levels.dropLast()), leaf: leaf)
            }
            if let listKind = block.kind.listKind, let number = block.kind.listNumber {
                let level = EditorListLevel(kind: listKind, number: fresh(number))
                return .listItem(EditorListPath(levels + [level], checked: block.kind.isChecked))
            }
            if case .inItem(let sliceLevels, let leaf) = block.kind {
                return .inItem(levels: levels + sliceLevels.map(mapped), leaf: freshLeaf(leaf))
            }
            return .inItem(levels: levels, leaf: leaf)
        }
        let kinds = blocks.map(kind(for:))
        let blockQuotes = blocks.map { targetQuotes + $0.quotes.map(fresh) }
        // The first block joins the paragraph at the caret and takes its kind, except at
        // the start of an empty or plain paragraph, where it keeps its own.
        let firstKind = atStart ? kinds[0] : targetKind
        let firstQuotes = atStart ? blockQuotes[0] : targetQuotes
        let lastKind = blocks.count == 1 ? firstKind : kinds[kinds.count - 1]
        let endQuotes = blocks.count == 1 ? firstQuotes : blockQuotes[blocks.count - 1]
        // Alignment (171-4): a paragraph pasted first joins the paragraph at the caret and
        // takes its alignment; a first block that keeps a kind of its own keeps its own
        // alignment, and so does every block after it.
        let aligns = blocks.map(\.align)
        let firstAlign = atStart && firstKind != .paragraph ? aligns[0] : targetAlign
        let endAlign = blocks.count == 1 ? firstAlign : aligns[aligns.count - 1]

        // The rest of the paragraph after the caret, which ends up after the pasted text.
        let tailRange = NSRange(location: caret, length: NSMaxRange(target.content) - caret)
        let tail = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: tailRange))

        let inserted = NSMutableAttributedString()
        var previousValue = ""
        for (index, block) in blocks.enumerated() {
            let isFirst = index == 0
            let isLast = index == blocks.count - 1
            let blockKind = isFirst ? firstKind : (isLast ? lastKind : kinds[index])
            let value = EditorText.blockValue(
                blockKind,
                quotes: isFirst ? firstQuotes : (isLast ? endQuotes : blockQuotes[index]),
                align: isFirst ? firstAlign : (isLast ? endAlign : aligns[index])
            )
            if index > 0 {
                inserted.append(NSAttributedString(string: "\n", attributes: [.yidhanBlock: previousValue]))
            }
            previousValue = value
            if blockKind.isRule {
                inserted.append(NSAttributedString(string: EditorText.ruleString, attributes: [.yidhanBlock: value]))
                continue
            }
            // Code joined to text brings its lines as hard breaks.
            let inlines = block.kind.isCode && !blockKind.isCode ? Self.codeLinesAsBreaks(block.inlines) : block.inlines
            for inline in inlines {
                switch inline {
                case .text(let text, let marks):
                    inserted.append(NSAttributedString(string: text, attributes: EditorText.attributes(block: value, marks: blockKind.holdsMarks ? marks : [])))
                case .hardBreak(let marks):
                    if blockKind.isCode {
                        inserted.append(NSAttributedString(string: "\n", attributes: [.yidhanBlock: value]))
                    } else {
                        inserted.append(NSAttributedString(string: EditorText.hardBreakString, attributes: EditorText.attributes(block: value, marks: marks)))
                    }
                }
            }
        }
        let newCaret = caret + inserted.length
        inserted.append(tail)
        storage.replaceCharacters(in: tailRange, with: inserted)

        // The paragraph the paste ends in has the target's `\n` (or none): give it the last
        // block's kind. With more than one block, the target's new `\n` already carries
        // the first block's kind. `normalize` spreads each kind from its `\n`.
        let end = paragraph(at: newCaret)
        if let terminator = end.terminator {
            storage.addAttribute(.yidhanBlock, value: EditorText.blockValue(lastKind, quotes: endQuotes, align: endAlign), range: NSRange(location: terminator, length: 1))
        } else {
            lastBlock = lastKind
            lastQuotes = endQuotes
            lastAlign = lastKind.holdsAlignment ? endAlign : nil
        }
        normalize(NSRange(location: target.content.location, length: newCaret - target.content.location + tail.length))
        if lastKind.isCode { settleCode(in: paragraph(at: newCaret)) }
        repairNesting()
        // The web's link rules after the paste (171-2): whitespace pasted at the end of a
        // link leaves it, and a pasted space can end a typed address.
        let pasted = NSRange(location: caret, length: newCaret - caret)
        applyLinkRules(inserted: pasted, changed: pasted)
        return newCaret
    }

    /// Text for a code block with every line break as `\n`, as ProseMirror reads a
    /// clipboard's CR LF and CR. U+2028 and U+2029 become `\n` too: in code the web would
    /// keep them, and the gate would then open the note read-only.
    static func codeLineBreaks(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")
    }

    /// A code block's text as paragraph content: each line break a hard break.
    static func codeLinesAsBreaks(_ inlines: [EditableInline]) -> [EditableInline] {
        var result: [EditableInline] = []
        for inline in inlines {
            guard case .text(let text, _) = inline else { result.append(inline); continue }
            for (index, line) in text.components(separatedBy: "\n").enumerated() {
                if index > 0 { result.append(.hardBreak([])) }
                if !line.isEmpty { result.append(.text(line, [])) }
            }
        }
        return result
    }

    /// Tiptap's link-on-paste (`pasteHandler`): over a selection, text that is exactly one
    /// link (by linkify, and `shouldAutoLink`) links the selection instead of replacing
    /// it. Not where every character selected is inline code (`canSetMark`). Returns the
    /// target, or nil for an ordinary paste.
    func linkOnPaste(_ slice: PasteSlice, over range: NSRange) -> String? {
        guard range.length > 0, let text = slice.linkOnPasteText, !text.isEmpty,
              let link = Linkify.find(text).first(where: { $0.isLink && $0.value == text }),
              Autolink.shouldAutoLink(link.value), LinkHref.isKeptByWeb(link.href) else { return nil }
        // In a code block the web pastes the address as text: code holds no link (171-3).
        if selectedParagraphs(range).contains(where: { !blockKind(of: $0).holdsMarks }) { return nil }
        let string = self.string
        let canSet = (range.location..<min(NSMaxRange(range), string.length)).contains { index in
            string.character(at: index) != EditorText.paragraphSeparator && !EditorText.marks(at: index, in: storage).contains(.code)
        }
        return canSet ? link.href : nil
    }

    /// The marks ProseMirror gives plain text pasted here (`$from.marks()`): those of the
    /// character before the caret in its paragraph, or of the paragraph's first character
    /// at its start. Marks chosen with nothing typed do not count.
    public func pasteContextMarks(at selection: NSRange) -> EditableMarks {
        let location = min(selection.location, string.length)
        let paragraph = self.paragraph(at: location)
        if location > paragraph.content.location { return EditorText.marks(at: location - 1, in: storage) }
        if paragraph.content.length > 0 { return EditorText.marks(at: paragraph.content.location, in: storage) }
        return []
    }
}

extension PasteSlice {
    /// Plain text, as ProseMirror pastes it with no HTML on the clipboard
    /// (`parseFromClipboard`): each run of line breaks ends a paragraph, blank lines
    /// included, so "a\n\nb" is two paragraphs. Every paragraph takes `marks`, the marks
    /// at the caret. Spaces and tabs are kept as they are.
    ///
    /// Text the web reads as Markdown (`PasteMarkdown.looksLikeMarkdown`) goes through
    /// `PasteMarkdown` instead; `pasteText` picks.
    public static func plainText(_ text: String, marks: EditableMarks) -> PasteSlice {
        guard !text.isEmpty else { return PasteSlice(blocks: []) }
        let lines = PasteText.split(text, onPattern: "(?:\r\n?|\n)+")
        var slice = PasteSlice(blocks: lines.map { line in
            Block(kind: .paragraph, inlines: line.isEmpty ? [] : [.text(line, marks)])
        }).readingLinkOnPaste()
        slice = PasteMarkRules.apply(to: slice)
        slice.plainText = text
        return slice
    }

    /// What the web makes of plain text on the clipboard: Markdown when it looks like
    /// Markdown (the web's `handlePaste`), otherwise plain paragraphs in the caret's marks.
    public static func pasteText(_ text: String, marks: EditableMarks) -> PasteSlice {
        if PasteMarkdown.looksLikeMarkdown(text) {
            var slice = PasteHTMLReader.slice(fromHTML: PasteMarkdown.html(from: text), preserveWhitespace: true)
            slice.plainText = text
            return slice
        }
        return plainText(text, marks: marks)
    }

    /// HTML on the clipboard (a web page, Mail, Notes), read into the v1 subset, then the
    /// web's paste rules for marks (`PasteMarkRules`).
    /// Whether clipboard HTML is empty or only whitespace. The web then reads the
    /// clipboard's text instead (`handlePaste`: `getData('text/html').trim()`).
    public static func isBlankHTML(_ html: String) -> Bool {
        html.trimmingCharacters(in: PasteMarkdown.jsTrimSet).isEmpty
    }

    /// `html(_:)`, or nil when the HTML cannot be read at all (nested past SwiftSoup's
    /// limit). The app then pastes the clipboard's text.
    public static func htmlIfReadable(_ html: String) -> PasteSlice? {
        PasteHTMLReader.readableSlice(fromHTML: html, preserveWhitespace: false).map { PasteMarkRules.apply(to: $0.readingLinkOnPaste()) }
    }

    public static func html(_ html: String) -> PasteSlice {
        PasteMarkRules.apply(to: PasteHTMLReader.slice(fromHTML: html, preserveWhitespace: false).readingLinkOnPaste())
    }
}

/// Tiptap's paste rules for the marks (`markPasteRule` in `@tiptap/core`, with the patterns
/// in the Highlight, Strike, Italic, Code and Bold extensions; Underline has none). They
/// run over the text of each pasted paragraph after an HTML or plain-text paste, not
/// after a Markdown paste. `^` is the start of each pasted paragraph.
///
/// Tiptap runs one rule at a time over the whole paste, each on the result of the one
/// before, in the order of its plugins: the extensions in reverse. So Highlight, Strike,
/// Italic (`*`, then `_`), Code, then Bold (`**`, then `__`).
///
/// Code excludes every other mark. A rule other than Code that matches text with code in
/// it (from where its own text starts) is refused there, and one refused match makes
/// Tiptap drop that rule's whole transaction: the rule then changes nothing anywhere in
/// the paste (`run` returns false when any handler returns null). Code itself is never
/// refused, and replaces the marks of the text it covers.
enum PasteMarkRules {
    private static let whitespace = PasteText.jsWhitespace

    /// A rule's match: `full` is what goes (the markers and the text), `inner` the text
    /// that takes the mark. Leading whitespace a pattern needs is in neither.
    struct Match: Sendable {
        let full: NSRange
        let inner: NSRange
        /// The link's target, for Link's rule.
        var href: String?
    }

    struct Rule: Sendable {
        let mark: EditableMarks
        let find: @Sendable (NSString) -> [Match]
    }

    static let rules: [Rule] = [
        delimited("==", "=", .highlight),
        delimited("~~", "~", .strike),
        delimited("*", "*", .italic),
        delimited("_", "_", .italic),
        Rule(mark: .code, find: code),
        delimited("**", "*", .bold),
        delimited("__", "_", .bold),
    ]

    /// `(?:^|\s)(M(?!\s+M)((?:[^C]+))M(?!\s+M))`, the pattern of every mark but Code.
    private static func delimited(_ marker: String, _ character: String, _ mark: EditableMarks) -> Rule {
        let m = NSRegularExpression.escapedPattern(for: marker)
        let c = NSRegularExpression.escapedPattern(for: character)
        let w = whitespace
        let pattern = try! NSRegularExpression(pattern: "(?:^|[\(w)])(\(m)(?![\(w)]+\(m))((?:[^\(c)]+))\(m)(?![\(w)]+\(m)))")
        return Rule(mark: mark) { text in
            pattern.matches(in: text as String, range: NSRange(location: 0, length: text.length)).map {
                Match(full: $0.range(at: 1), inner: $0.range(at: 2))
            }
        }
    }

    /// Code's `pasteRegexMatch`: `` `x` ``, skipped where a backtick comes right before.
    private static let codePattern = try! NSRegularExpression(pattern: "`([^`]+)`(?!`)")
    private static func code(_ text: NSString) -> [Match] {
        codePattern.matches(in: text as String, range: NSRange(location: 0, length: text.length)).compactMap { match in
            if match.range.location > 0, text.character(at: match.range.location - 1) == 0x60 { return nil }
            return Match(full: match.range, inner: match.range(at: 1))
        }
    }

    static func apply(to slice: PasteSlice) -> PasteSlice {
        var slice = slice
        var paragraphs = slice.blocks.map { PasteCharacters($0.inlines) }
        // Tiptap's paste rules skip code blocks (171-3).
        let isCode = slice.blocks.map { !$0.kind.holdsMarks }
        for rule in rules {
            let found = paragraphs.indices.map { isCode[$0] ? [] : rule.find(paragraphs[$0].text) }
            if rule.mark != .code {
                let refused = zip(paragraphs, found).contains { characters, matches in
                    matches.contains { characters.hasCode(in: $0.inner.location..<NSMaxRange($0.full)) }
                }
                if refused { continue }
            }
            for index in paragraphs.indices {
                paragraphs[index].apply(found[index], mark: rule.mark)
            }
        }
        // Link's paste rule last: its extension comes first in Tiptap's list (priority
        // 1000), and the rules run in reverse (171-2).
        let links = paragraphs.indices.map { isCode[$0] ? [] : linkMatches(paragraphs[$0].text) }
        let refused = zip(paragraphs, links).contains { characters, matches in
            matches.contains { characters.hasCode(in: $0.full.location..<NSMaxRange($0.full)) }
        }
        if !refused {
            for index in paragraphs.indices {
                paragraphs[index].apply(links[index])
            }
        }
        for index in slice.blocks.indices {
            slice.blocks[index].inlines = paragraphs[index].inlines
        }
        return slice
    }

    /// The Link extension's paste rule (`findPlainUrls`): linkify's links in the text that
    /// Tiptap allows and `shouldAutoLink` passes. iOS also leaves out a target its gate
    /// would refuse.
    static func linkMatches(_ text: NSString) -> [Match] {
        Linkify.find(text as String).compactMap { link in
            guard LinkHref.tiptapAllows(link.value), Autolink.shouldAutoLink(link.value), LinkHref.isKeptByWeb(link.href) else { return nil }
            let range = NSRange(location: link.start, length: link.end - link.start)
            return Match(full: range, inner: range, href: link.href)
        }
    }
}

/// A paragraph's inline content as UTF-16 units with marks, so a paste rule can match
/// across runs and delete its markers.
struct PasteCharacters {
    /// One unit each. A hard break is U+FFFC in `text`, as Tiptap's `textBetween` leaf.
    private var units: [unichar] = []
    private var marks: [EditableMarks] = []
    private var isBreak: [Bool] = []

    init(_ inlines: [EditableInline]) {
        for inline in inlines {
            switch inline {
            case .text(let text, let mark):
                for unit in text.utf16 {
                    units.append(unit)
                    marks.append(mark)
                    isBreak.append(false)
                }
            case .hardBreak(let mark):
                units.append(0xFFFC)
                marks.append(mark)
                isBreak.append(true)
            }
        }
    }

    /// The text a rule reads.
    var text: NSString { String(utf16CodeUnits: units, count: units.count) as NSString }

    var inlines: [EditableInline] {
        var result: [EditableInline] = []
        var index = 0
        while index < units.count {
            if isBreak[index] {
                result.append(.hardBreak(marks[index]))
                index += 1
                continue
            }
            var end = index
            while end < units.count, !isBreak[end], marks[end] == marks[index] { end += 1 }
            result.append(.text(String(utf16CodeUnits: Array(units[index..<end]), count: end - index), marks[index]))
            index = end
        }
        return result
    }

    /// Whether any unit in the range is inline code.
    func hasCode(in range: Range<Int>) -> Bool {
        range.contains { $0 < marks.count && marks[$0].contains(.code) }
    }

    /// Link's matches: each one's text takes its link, replacing any link there was.
    mutating func apply(_ links: [PasteMarkRules.Match]) {
        for link in links {
            guard let href = link.href else { continue }
            for index in link.full.location..<NSMaxRange(link.full) where index < marks.count {
                marks[index] = marks[index].adding(.link(href))
            }
        }
    }

    /// Every match, left to right: the markers go and the captured text takes the mark.
    /// Positions after a match move by what it removed, as Tiptap maps them.
    mutating func apply(_ matches: [PasteMarkRules.Match], mark: EditableMarks) {
        var removed = 0
        for match in matches {
            let full = match.full
            let inner = match.inner
            let fullStart = full.location - removed
            let innerStart = inner.location - removed
            let innerEnd = innerStart + inner.length
            let fullEnd = fullStart + full.length
            // Closing marker first, then the opening one, as Tiptap deletes them.
            remove(innerEnd..<fullEnd)
            remove(fullStart..<innerStart)
            for index in fullStart..<(fullStart + inner.length) { marks[index] = marks[index].adding(mark) }
            removed += full.length - inner.length
        }
    }

    private mutating func remove(_ range: Range<Int>) {
        guard !range.isEmpty else { return }
        units.removeSubrange(range)
        marks.removeSubrange(range)
        isBreak.removeSubrange(range)
    }
}

/// String helpers that keep UTF-16 units as they are.
enum PasteText {
    /// JavaScript's `\s`, for patterns ported from the web.
    static let jsWhitespace = "\\t\\n\\u000B\\f\\r \\u00A0\\u1680\\u2000-\\u200A\\u2028\\u2029\\u202F\\u205F\\u3000\\uFEFF"

    /// `text.split(new RegExp(pattern))`, in UTF-16 units.
    static func split(_ text: String, onPattern pattern: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: pattern)
        let string = text as NSString
        var parts: [String] = []
        var start = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: string.length)) {
            parts.append(string.substring(with: NSRange(location: start, length: match.range.location - start)))
            start = NSMaxRange(match.range)
        }
        parts.append(string.substring(from: start))
        return parts
    }
}
