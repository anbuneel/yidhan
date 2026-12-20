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
        /// A paragraph, a heading, or a list item. A list item's number only keeps two
        /// lists of the slice apart; the paste gives each list a fresh number.
        public var kind: EditorBlockKind
        public var inlines: [EditableInline]

        public init(kind: EditorBlockKind, inlines: [EditableInline]) {
            self.kind = kind
            self.inlines = inlines
        }
    }

    public var blocks: [Block]

    public init(blocks: [Block]) {
        self.blocks = blocks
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
        let range = EditorText.graphemeAligned(selection, in: string)
        guard !slice.isEmpty else { return NSMaxRange(range) }
        storage.beginEditing()
        defer { storage.endEditing() }
        let caret = range.length > 0 ? replace(range, with: "", marks: []) : range.location
        pending = nil
        smartRuleUndo = nil

        let target = paragraph(at: caret)
        let targetKind = blockKind(of: target)
        let atStart = caret == target.content.location && !targetKind.isListItem && targetKind == .paragraph

        // Each list of the slice gets one fresh number; in a list item, everything joins it.
        var numbers: [Int: Int] = [:]
        func kind(for block: PasteSlice.Block) -> EditorBlockKind {
            if case .listItem(var path) = targetKind {
                path.checked = path.isTaskItem && block.kind.isChecked
                return .listItem(path)
            }
            guard let listKind = block.kind.listKind, let number = block.kind.listNumber else { return block.kind }
            let fresh: Int
            if let known = numbers[number] {
                fresh = known
            } else {
                fresh = newListNumber()
                numbers[number] = fresh
            }
            return listKind == .task ? .taskItem(list: fresh, checked: block.kind.isChecked) : listKind.item(list: fresh)
        }
        let kinds = slice.blocks.map(kind(for:))
        let firstKind = atStart ? kinds[0] : targetKind
        let lastKind = slice.blocks.count == 1 ? firstKind : kinds[kinds.count - 1]

        // The rest of the paragraph after the caret, which ends up after the pasted text.
        let tailRange = NSRange(location: caret, length: NSMaxRange(target.content) - caret)
        let tail = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: tailRange))

        let inserted = NSMutableAttributedString()
        for (index, block) in slice.blocks.enumerated() {
            let blockKind = index == 0 ? firstKind : (index == slice.blocks.count - 1 ? lastKind : kinds[index])
            if index > 0 {
                let previousKind = index == 1 ? firstKind : kinds[index - 1]
                inserted.append(NSAttributedString(string: "\n", attributes: [.yidhanBlock: previousKind.attributeValue]))
            }
            for inline in block.inlines {
                switch inline {
                case .text(let text, let marks):
                    inserted.append(NSAttributedString(string: text, attributes: EditorText.attributes(block: blockKind.attributeValue, marks: marks)))
                case .hardBreak(let marks):
                    inserted.append(NSAttributedString(string: EditorText.hardBreakString, attributes: EditorText.attributes(block: blockKind.attributeValue, marks: marks)))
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
            storage.addAttribute(.yidhanBlock, value: lastKind.attributeValue, range: NSRange(location: terminator, length: 1))
        } else {
            lastBlock = lastKind
        }
        normalize(NSRange(location: target.content.location, length: newCaret - target.content.location + tail.length))
        repairNesting()
        return newCaret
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
        let slice = PasteSlice(blocks: lines.map { line in
            Block(kind: .paragraph, inlines: line.isEmpty ? [] : [.text(line, marks)])
        })
        return PasteMarkRules.apply(to: slice)
    }

    /// What the web makes of plain text on the clipboard: Markdown when it looks like
    /// Markdown (the web's `handlePaste`), otherwise plain paragraphs in the caret's marks.
    public static func pasteText(_ text: String, marks: EditableMarks) -> PasteSlice {
        if PasteMarkdown.looksLikeMarkdown(text) {
            return PasteHTMLReader.slice(fromHTML: PasteMarkdown.html(from: text), preserveWhitespace: true)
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
        PasteHTMLReader.readableSlice(fromHTML: html, preserveWhitespace: false).map(PasteMarkRules.apply(to:))
    }

    public static func html(_ html: String) -> PasteSlice {
        PasteMarkRules.apply(to: PasteHTMLReader.slice(fromHTML: html, preserveWhitespace: false))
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
        for rule in rules {
            let found = paragraphs.map { rule.find($0.text) }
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
        for index in slice.blocks.indices {
            slice.blocks[index].inlines = paragraphs[index].inlines
        }
        return slice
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
