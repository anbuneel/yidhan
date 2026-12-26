import Foundation

// The editor's text storage, as plain Foundation, so `swift test` on macOS covers it.
//
// The text view holds one attributed string. Its shape:
//
// - `\n` ends a paragraph. Every textblock of the model is one paragraph: a paragraph, a
//   heading, or one list item. A code block is one paragraph per line (171-3): the `\n`
//   between two lines of one code block is a newline in its code. A horizontal rule is
//   one paragraph holding only U+FFFC (`ruleCharacter`). The last paragraph has no `\n`
//   after it.
// - U+2028 is a hard break (`<br>`). A code block holds none.
// - Every character carries `.yidhanBlock`, the kind of the paragraph it is in, and the
//   quotes it is in (171-3), as one string. A paragraph's kind is read from its `\n`. The
//   last paragraph has none, so its kind and quotes are kept beside the string
//   (`EditorEngine.lastBlock`, `lastQuotes`); that is how an empty last heading or list
//   item keeps its type.
// - A paragraph's or heading's alignment (171-4) is part of the same value, `@` and the
//   alignment after the kind, and kept beside the string for the last paragraph
//   (`EditorEngine.lastAlign`). Code and rules hold none.
// - Text and hard breaks carry `.yidhanMarks` when they have marks, and `.yidhanLink`
//   when they are a link (171-2). A `\n`, code and a rule never carry either.
//
// These are the semantic attributes, and the only ones read back into the model. The
// app derives fonts, colours and paragraph styles from them and never reads those back.
//
// Text is moved as UTF-16 code units through `NSString`, never through anything that
// normalises: a composed and a decomposed é keep their bytes.

extension NSAttributedString.Key {
    /// The paragraph kind, an `EditorBlockKind.attributeValue` string.
    public static let yidhanBlock = NSAttributedString.Key("YidhanBlock")
    /// `EditableMarks.rawValue` as an `NSNumber`. Absent means no marks.
    public static let yidhanMarks = NSAttributedString.Key("YidhanMarks")
    /// `EditableMarks.link`, the link's `href`, as a string (171-2). Absent means no link.
    /// Set and read only through `EditorText.setMarks` and `EditorText.marks(at:in:)`.
    public static let yidhanLink = NSAttributedString.Key("YidhanLink")
}

/// What one paragraph of the text view is.
public enum EditorBlockKind: Hashable, Sendable {
    case paragraph
    case heading(HeadingLevel)
    /// A list item, and the lists it is in (178).
    case listItem(EditorListPath)
    /// One line of a code block (171-3). Lines next to each other with the same number
    /// are one code block; the number only keeps two adjacent code blocks apart.
    case codeBlock(Int)
    /// A horizontal rule (171-3): a paragraph that holds only `EditorText.ruleCharacter`.
    case horizontalRule
    /// A block inside a list item after the item's first paragraph (171-4): `leaf` is a
    /// paragraph, heading, code line or rule. `levels` names the item, the last item of the
    /// innermost of those lists, as a nested item's path names the item it hangs from.
    /// The paragraph's quotes hold every quote it is in, as any paragraph's do: first the
    /// quotes the item is in, then the quotes inside the item. A list inside one of those
    /// inner quotes is outside what the editor holds (the gate refuses it).
    indirect case inItem(levels: [EditorListLevel], leaf: EditorBlockKind)

    /// An item of a top-level bullet list. Items with the same `list` that sit next to
    /// each other are one list; the number only keeps two adjacent lists apart.
    public static func bulletItem(list: Int) -> EditorBlockKind {
        .listItem(EditorListPath([EditorListLevel(kind: .bullet, number: list)]))
    }

    /// An item of a top-level ordered list.
    public static func orderedItem(list: Int) -> EditorBlockKind {
        .listItem(EditorListPath([EditorListLevel(kind: .ordered, number: list)]))
    }

    /// An item of a top-level checklist (178-2).
    public static func taskItem(list: Int, checked: Bool = false) -> EditorBlockKind {
        .listItem(EditorListPath([EditorListLevel(kind: .task, number: list)], checked: checked))
    }

    public var isListItem: Bool {
        if case .listItem = self { return true }
        return false
    }

    /// The block's own kind: for a block inside an item, its leaf; otherwise itself.
    public var leafKind: EditorBlockKind {
        if case .inItem(_, let leaf) = self { return leaf }
        return self
    }

    /// Whether this block is inside a list item after the item's first paragraph (171-4).
    public var isInItem: Bool {
        if case .inItem = self { return true }
        return false
    }

    /// The levels of the item a block inside an item belongs to (171-4); nil otherwise.
    public var itemLevels: [EditorListLevel]? {
        if case .inItem(let levels, _) = self { return levels }
        return nil
    }

    /// The same block with another leaf kind, inside the same item.
    public func withLeaf(_ leaf: EditorBlockKind) -> EditorBlockKind {
        if case .inItem(let levels, _) = self { return .inItem(levels: levels, leaf: leaf) }
        return leaf
    }

    /// Whether this is a line of a code block.
    public var isCode: Bool {
        if case .codeBlock = leafKind { return true }
        return false
    }

    /// The code block this line belongs to; nil for anything else.
    public var codeNumber: Int? {
        if case .codeBlock(let number) = leafKind { return number }
        return nil
    }

    /// Whether this is a horizontal rule.
    public var isRule: Bool { leafKind == .horizontalRule }

    /// Whether marks and inline text belong here: a paragraph, heading or list item. Code
    /// holds plain text; a rule holds nothing.
    public var holdsMarks: Bool { !isCode && !isRule }

    /// Whether this block can be aligned: the web's TextAlign covers paragraphs and
    /// headings, a list item's paragraph included, and not code or rules (171-4).
    public var holdsAlignment: Bool { !isCode && !isRule }

    /// The lists this item is in, outermost first; nil for a paragraph or heading.
    public var listPath: EditorListPath? {
        if case .listItem(let path) = self { return path }
        return nil
    }

    /// A string, so `NSAttributedString` compares runs with `isEqual:` reliably. A list
    /// item is its levels joined by `/`, with `/x` after them when its box is ticked. Only
    /// a task item has a box, so a tick on any other item is never written: an item lifted
    /// out of a checklist leaves its tick behind. The quotes a paragraph is in come before
    /// this (`EditorText.blockValue`).
    public var attributeValue: String {
        switch self {
        case .paragraph: "p"
        case .heading(let level): "h\(level.rawValue)"
        case .listItem(let path):
            path.levels.map(\.attributeValue).joined(separator: "/") + (path.isTaskItem && path.checked ? "/x" : "")
        case .codeBlock(let number): "pre \(number)"
        case .horizontalRule: "hr"
        case .inItem(let levels, let leaf):
            levels.map(\.attributeValue).joined(separator: "/") + "/" + leaf.attributeValue
        }
    }

    /// The kind in a `.yidhanBlock` value, its quotes left out.
    public init?(attributeValue value: String) {
        let value = EditorText.splitBlockValue(value).kind
        switch value {
        case "p": self = .paragraph
        case "h1": self = .heading(.one)
        case "h2": self = .heading(.two)
        case "h3": self = .heading(.three)
        case "hr": self = .horizontalRule
        case _ where value.hasPrefix("pre "):
            guard let number = Int(value.dropFirst(4)) else { return nil }
            self = .codeBlock(number)
        default:
            // List levels, then nothing (an item), `x` (a ticked task item), or the quotes
            // and leaf kind of a block inside the item (171-4).
            let parts = value.split(separator: "/", omittingEmptySubsequences: false)
            var levels: [EditorListLevel] = []
            var index = 0
            while index < parts.count, let level = EditorListLevel(attributeValue: parts[index]) {
                levels.append(level)
                index += 1
            }
            guard !levels.isEmpty else { return nil }
            let rest = parts[index...]
            if rest.isEmpty || rest == ["x"] {
                let checked = !rest.isEmpty
                guard !checked || levels[levels.count - 1].kind == .task else { return nil }
                self = .listItem(EditorListPath(levels, checked: checked))
                return
            }
            guard rest.count == 1, let leaf = EditorBlockKind(leafValue: rest.first!) else { return nil }
            self = .inItem(levels: levels, leaf: leaf)
        }
    }

    /// A leaf kind's own value: a paragraph, heading, code line or rule.
    private init?(leafValue value: Substring) {
        switch value {
        case "p": self = .paragraph
        case "h1": self = .heading(.one)
        case "h2": self = .heading(.two)
        case "h3": self = .heading(.three)
        case "hr": self = .horizontalRule
        case _ where value.hasPrefix("pre "):
            guard let number = Int(value.dropFirst(4)) else { return nil }
            self = .codeBlock(number)
        default: return nil
        }
    }
}

/// One list an item is in: its kind, and a number that names it. Two lists never share a
/// number, so items with the same path are items of the same list, wherever they are.
public struct EditorListLevel: Hashable, Sendable {
    public var kind: EditorListKind
    public var number: Int

    public init(kind: EditorListKind, number: Int) {
        self.kind = kind
        self.number = number
    }

    var attributeValue: String {
        switch kind {
        case .bullet: "ul \(number)"
        case .ordered: "ol \(number)"
        case .task: "tl \(number)"
        }
    }

    init?(attributeValue value: Substring) {
        let parts = value.split(separator: " ")
        guard parts.count == 2, let number = Int(parts[1]) else { return nil }
        switch parts[0] {
        case "ul": kind = .bullet
        case "ol": kind = .ordered
        case "tl": kind = .task
        default: return nil
        }
        self.number = number
    }
}

/// The lists a list item is in, outermost first; never empty. The last level is the
/// item's own list, so `depth` 1 is a top-level item. The text view holds the tree flat:
/// an item whose path is its neighbour's plus one level is the first item of a list
/// nested in that neighbour (or in the item that neighbour is nested in).
///
/// It also carries the item's tick (178-2), so the tick moves with the item through every
/// structural edit, as the kind does. Two items of one list can differ in `checked`, so
/// a question about where an item sits compares `levels`, never whole paths.
public struct EditorListPath: Hashable, Sendable {
    public var levels: [EditorListLevel]
    /// Whether the item's box is ticked. Only an item of a task list has a box;
    /// `repairNesting` clears it on any other item.
    public var checked: Bool

    public init(_ levels: [EditorListLevel], checked: Bool = false) {
        precondition(!levels.isEmpty, "a list path names at least one list")
        self.levels = levels
        self.checked = checked
    }

    /// The same item, tick and all, in other lists.
    func replacingLevels(_ levels: [EditorListLevel]) -> EditorListPath {
        EditorListPath(levels, checked: checked)
    }

    /// Whether the item has a box: its own list is a checklist.
    public var isTaskItem: Bool { list.kind == .task }

    public var depth: Int { levels.count }
    /// The item's own list.
    public var list: EditorListLevel { levels[levels.count - 1] }

    /// Whether `other` is this path with more levels after it: an item of a list nested
    /// somewhere inside an item of this one.
    func isPrefix(of other: EditorListPath) -> Bool {
        other.levels.count > levels.count && Array(other.levels[0..<levels.count]) == levels
    }

    /// How many levels, from the outside, two paths share.
    func sharedDepth(with other: EditorListPath) -> Int {
        var count = 0
        while count < levels.count, count < other.levels.count, levels[count] == other.levels[count] { count += 1 }
        return count
    }
}

/// A paragraph of the text storage, in UTF-16 offsets.
public struct EditorParagraph: Equatable, Sendable {
    /// The paragraph's text and hard breaks, without its `\n`.
    public let content: NSRange
    /// The offset of the `\n` that ends it; nil for the last paragraph.
    public let terminator: Int?

    /// Content and terminator together.
    public var full: NSRange {
        NSRange(location: content.location, length: content.length + (terminator == nil ? 0 : 1))
    }
}

/// The two directions of conversion, and paragraph lookup.
public enum EditorText {
    public static let paragraphSeparator: unichar = 0x0A
    public static let hardBreak: unichar = 0x2028
    static let hardBreakString = "\u{2028}"
    /// What a horizontal rule's paragraph holds: one U+FFFC, so the rule has a line to
    /// draw on and the caret a place before and after it (171-3).
    public static let ruleCharacter: unichar = 0xFFFC
    public static let ruleString = "\u{FFFC}"

    // MARK: Quotes (171-3)

    /// The `.yidhanBlock` value for a paragraph: the quotes it is in, outermost first, as
    /// `q N/` each, then its kind, then `@` and its alignment when it has one (171-4).
    /// Each quote has a number of its own, as each list does, so paragraphs next to each
    /// other with the same quote are in one quote. Code and rules take no alignment, as
    /// the web's TextAlign covers paragraphs and headings only.
    public static func blockValue(_ kind: EditorBlockKind, quotes: [Int], align: TextAlign? = nil) -> String {
        let base = quotes.map { "q \($0)/" }.joined() + kind.attributeValue
        guard let align, kind.holdsAlignment else { return base }
        return base + "@" + align.rawValue
    }

    /// The alignment in a `.yidhanBlock` value; nil for none (171-4).
    public static func alignment(inBlockValue value: String) -> TextAlign? {
        guard let at = value.lastIndex(of: "@") else { return nil }
        return TextAlign(rawValue: String(value[value.index(after: at)...]))
    }

    /// The alignment of the paragraph whose character is at `index`.
    static func alignment(at index: Int, in text: NSAttributedString) -> TextAlign? {
        (text.attribute(.yidhanBlock, at: index, effectiveRange: nil) as? String).flatMap(alignment(inBlockValue:))
    }

    /// A `.yidhanBlock` value split into its quotes and its kind's own value, its
    /// alignment left out.
    public static func splitBlockValue(_ value: String) -> (quotes: [Int], kind: String) {
        var value = value
        if let at = value.lastIndex(of: "@") { value = String(value[..<at]) }
        guard value.hasPrefix("q ") else { return ([], value) }
        var quotes: [Int] = []
        var rest = Substring(value)
        while rest.hasPrefix("q "), let slash = rest.firstIndex(of: "/"), let number = Int(rest[rest.index(rest.startIndex, offsetBy: 2)..<slash]) {
            quotes.append(number)
            rest = rest[rest.index(after: slash)...]
        }
        return (quotes, String(rest))
    }

    /// The quotes of the paragraph whose character is at `index`.
    static func quotes(at index: Int, in text: NSAttributedString) -> [Int] {
        guard let value = text.attribute(.yidhanBlock, at: index, effectiveRange: nil) as? String else { return [] }
        return splitBlockValue(value).quotes
    }

    /// What a document looks like in the text view.
    public struct Content {
        public let text: NSAttributedString
        /// The kind of the last paragraph.
        public let lastBlock: EditorBlockKind
        /// The quotes the last paragraph is in (171-3).
        public let lastQuotes: [Int]
        /// The last paragraph's alignment (171-4).
        public let lastAlign: TextAlign?
        /// Whether an empty text view means no blocks (the `""` note) or one empty
        /// paragraph (`<p></p>`). Both look empty; they are different stored notes.
        public let emptyIsNoBlocks: Bool
        /// The highest list, quote or code block number used, so new ones get fresh numbers.
        public let lastListNumber: Int
    }

    // MARK: Model to text

    public static func content(for document: EditableDocument) -> Content {
        var paragraphs: [(kind: EditorBlockKind, quotes: [Int], inlines: [EditableInline], align: TextAlign?)] = []
        // Lists, quotes and code blocks share one count, so every number is fresh.
        var number = 0
        // Every list, nested ones too, gets its own number, in document order.
        func flatten(_ items: [EditableListItem], kind: EditorListKind, parents: [EditorListLevel], quotes: [Int]) {
            number += 1
            let path = parents + [EditorListLevel(kind: kind, number: number)]
            for item in items {
                paragraphs.append((.listItem(EditorListPath(path, checked: kind == .task && item.checked)), quotes, item.content, item.align))
                addInItem(item.blocks, levels: path, inner: [], quotes: quotes)
            }
        }
        // The blocks after an item's first paragraph (171-4): nested lists as items of
        // their own, everything else as blocks inside the item.
        func addInItem(_ blocks: [EditableBlock], levels: [EditorListLevel], inner: [Int], quotes: [Int]) {
            func leaf(_ kind: EditorBlockKind) -> EditorBlockKind { .inItem(levels: levels, leaf: kind) }
            let all = quotes + inner
            for block in blocks {
                switch block {
                case .paragraph(let content, let align):
                    paragraphs.append((leaf(.paragraph), all, content, align))
                case .heading(let level, let content, let align):
                    paragraphs.append((leaf(.heading(level)), all, content, align))
                case .bulletList(let items):
                    flatten(items, kind: .bullet, parents: levels, quotes: quotes)
                case .orderedList(let items):
                    flatten(items, kind: .ordered, parents: levels, quotes: quotes)
                case .taskList(let items):
                    flatten(items, kind: .task, parents: levels, quotes: quotes)
                case .blockquote(let quoted):
                    number += 1
                    addInItem(quoted, levels: levels, inner: inner + [number], quotes: quotes)
                case .codeBlock(let code):
                    number += 1
                    for line in code.text.components(separatedBy: "\n") {
                        paragraphs.append((leaf(.codeBlock(number)), all, line.isEmpty ? [] : [.text(line, [])], nil))
                    }
                case .horizontalRule:
                    paragraphs.append((leaf(.horizontalRule), all, [.text(ruleString, [])], nil))
                }
            }
        }
        func add(_ blocks: [EditableBlock], quotes: [Int]) {
            for block in blocks {
                switch block {
                case .paragraph(let content, let align):
                    paragraphs.append((.paragraph, quotes, content, align))
                case .heading(let level, let content, let align):
                    paragraphs.append((.heading(level), quotes, content, align))
                case .bulletList(let items):
                    flatten(items, kind: .bullet, parents: [], quotes: quotes)
                case .orderedList(let items):
                    flatten(items, kind: .ordered, parents: [], quotes: quotes)
                case .taskList(let items):
                    flatten(items, kind: .task, parents: [], quotes: quotes)
                case .blockquote(let quoted):
                    number += 1
                    add(quoted, quotes: quotes + [number])
                case .codeBlock(let code):
                    number += 1
                    for line in code.text.components(separatedBy: "\n") {
                        paragraphs.append((.codeBlock(number), quotes, line.isEmpty ? [] : [.text(line, [])], nil))
                    }
                case .horizontalRule:
                    paragraphs.append((.horizontalRule, quotes, [.text(ruleString, [])], nil))
                }
            }
        }
        add(document.blocks, quotes: [])

        let text = NSMutableAttributedString()
        for (index, paragraph) in paragraphs.enumerated() {
            let block = blockValue(paragraph.kind, quotes: paragraph.quotes, align: paragraph.align)
            for inline in paragraph.inlines {
                switch inline {
                case .text(let string, let marks):
                    text.append(NSAttributedString(string: string, attributes: attributes(block: block, marks: marks)))
                case .hardBreak(let marks):
                    text.append(NSAttributedString(string: hardBreakString, attributes: attributes(block: block, marks: marks)))
                }
            }
            if index < paragraphs.count - 1 {
                text.append(NSAttributedString(string: "\n", attributes: [.yidhanBlock: block]))
            }
        }
        return Content(
            text: text,
            lastBlock: paragraphs.last?.kind ?? .paragraph,
            lastQuotes: paragraphs.last?.quotes ?? [],
            lastAlign: paragraphs.last?.align,
            emptyIsNoBlocks: document.blocks.isEmpty,
            lastListNumber: number
        )
    }

    static func attributes(block: String, marks: EditableMarks) -> [NSAttributedString.Key: Any] {
        var attributes: [NSAttributedString.Key: Any] = [.yidhanBlock: block]
        if marks.rawValue != 0 { attributes[.yidhanMarks] = NSNumber(value: marks.rawValue) }
        if let link = marks.link { attributes[.yidhanLink] = link }
        return attributes
    }

    /// Gives a range these marks, link included, replacing the marks it had.
    public static func setMarks(_ marks: EditableMarks, range: NSRange, in text: NSMutableAttributedString) {
        guard range.length > 0 else { return }
        if marks.rawValue == 0 {
            text.removeAttribute(.yidhanMarks, range: range)
        } else {
            text.addAttribute(.yidhanMarks, value: NSNumber(value: marks.rawValue), range: range)
        }
        if let link = marks.link {
            text.addAttribute(.yidhanLink, value: link, range: range)
        } else {
            text.removeAttribute(.yidhanLink, range: range)
        }
    }

    /// The longest run from `index` that has the same marks, link included, within `limit`.
    public static func markRun(at index: Int, in text: NSAttributedString, within limit: NSRange) -> NSRange {
        var marksRun = NSRange()
        var linkRun = NSRange()
        _ = text.attribute(.yidhanMarks, at: index, longestEffectiveRange: &marksRun, in: limit)
        _ = text.attribute(.yidhanLink, at: index, longestEffectiveRange: &linkRun, in: limit)
        return NSIntersectionRange(marksRun, linkRun)
    }

    // MARK: Text to model

    /// The model for the text view's content. `\n` is a block boundary and U+2028 a hard
    /// break here, before any model is built; the save rules never see either.
    ///
    /// `lastQuotes` and `lastAlign` have no default: a caller that leaves them out would
    /// take the last paragraph out of its quote, or drop its alignment.
    public static func document(
        from text: NSAttributedString,
        lastBlock: EditorBlockKind,
        lastQuotes: [Int],
        lastAlign: TextAlign?,
        emptyIsNoBlocks: Bool
    ) -> EditableDocument {
        let string = text.string as NSString
        if string.length == 0, lastBlock == .paragraph, lastQuotes.isEmpty, lastAlign == nil, emptyIsNoBlocks {
            return EditableDocument(blocks: [])
        }
        var builder = BlockTreeBuilder()
        for paragraph in paragraphs(in: string) {
            let kind = blockKind(of: paragraph, in: text, lastBlock: lastBlock)
            let quotes = paragraph.terminator.map { quotes(at: $0, in: text) } ?? lastQuotes
            let align = paragraph.terminator.map { alignment(at: $0, in: text) } ?? lastAlign
            switch kind.leafKind {
            case .codeBlock:
                builder.add(kind, quotes: quotes, code: string.substring(with: paragraph.content))
            default:
                builder.add(kind, quotes: quotes, inlines: inlineContent(of: paragraph.content, in: text), align: kind.holdsAlignment ? align : nil)
            }
        }
        return EditableDocument(blocks: builder.finish())
    }

    /// A paragraph's kind: from its `\n`, or `lastBlock` for the last paragraph.
    public static func blockKind(of paragraph: EditorParagraph, in text: NSAttributedString, lastBlock: EditorBlockKind) -> EditorBlockKind {
        guard let terminator = paragraph.terminator else { return lastBlock }
        return blockKind(at: terminator, in: text) ?? .paragraph
    }

    static func blockKind(at index: Int, in text: NSAttributedString) -> EditorBlockKind? {
        (text.attribute(.yidhanBlock, at: index, effectiveRange: nil) as? String).flatMap(EditorBlockKind.init(attributeValue:))
    }

    public static func marks(at index: Int, in text: NSAttributedString) -> EditableMarks {
        let number = text.attribute(.yidhanMarks, at: index, effectiveRange: nil) as? NSNumber
        let link = text.attribute(.yidhanLink, at: index, effectiveRange: nil) as? String
        return EditableMarks(rawValue: number?.uint8Value ?? 0, link: link)
    }

    private static func inlineContent(of range: NSRange, in text: NSAttributedString) -> [EditableInline] {
        let string = text.string as NSString
        var result: [EditableInline] = []
        var runStart = range.location
        var location = range.location
        let end = NSMaxRange(range)
        while location <= end {
            let atEnd = location == end
            let isBreak = !atEnd && string.character(at: location) == hardBreak
            let marksChange = !atEnd && location > runStart && marks(at: location, in: text) != marks(at: runStart, in: text)
            if atEnd || isBreak || marksChange {
                if location > runStart {
                    let piece = string.substring(with: NSRange(location: runStart, length: location - runStart))
                    result.append(.text(piece, marks(at: runStart, in: text)))
                }
                if isBreak {
                    result.append(.hardBreak(marks(at: location, in: text)))
                    runStart = location + 1
                } else {
                    runStart = location
                }
            }
            location += 1
        }
        return NoteHTMLSerializer.normalized(result)
    }

    // MARK: Paragraphs

    public static func paragraph(at location: Int, in string: NSString) -> EditorParagraph {
        let location = min(max(location, 0), string.length)
        let before = string.range(of: "\n", options: .backwards, range: NSRange(location: 0, length: location))
        let start = before.location == NSNotFound ? 0 : before.location + 1
        let after = string.range(of: "\n", options: [], range: NSRange(location: location, length: string.length - location))
        if after.location == NSNotFound {
            return EditorParagraph(content: NSRange(location: start, length: string.length - start), terminator: nil)
        }
        return EditorParagraph(content: NSRange(location: start, length: after.location - start), terminator: after.location)
    }

    /// Every paragraph a range touches, in order. A range that ends right after a `\n`
    /// touches the paragraph that starts there.
    public static func paragraphs(touching range: NSRange, in string: NSString) -> [EditorParagraph] {
        var result: [EditorParagraph] = []
        var location = range.location
        while true {
            let paragraph = paragraph(at: location, in: string)
            result.append(paragraph)
            guard let terminator = paragraph.terminator, terminator + 1 <= NSMaxRange(range) else { break }
            location = terminator + 1
        }
        return result
    }

    public static func paragraphs(in string: NSString) -> [EditorParagraph] {
        paragraphs(touching: NSRange(location: 0, length: string.length), in: string)
    }

    // MARK: Graphemes

    /// The nearest grapheme boundary at or before `location`. A caret the editor sets
    /// must never land between a letter and its accent or inside an emoji sequence
    /// (167-1 RESULTS.md, finding 2).
    public static func graphemeBoundary(atOrBefore location: Int, in string: NSString) -> Int {
        let location = min(max(location, 0), string.length)
        guard location < string.length else { return location }
        return string.rangeOfComposedCharacterSequence(at: location).location
    }

    /// A range widened to whole graphemes at both ends. A caret only moves back to a
    /// boundary; it never grows into a selection.
    public static func graphemeAligned(_ range: NSRange, in string: NSString) -> NSRange {
        guard string.length > 0 else { return NSRange(location: 0, length: 0) }
        let start = graphemeBoundary(atOrBefore: range.location, in: string)
        if range.length == 0 { return NSRange(location: start, length: 0) }
        var end = min(NSMaxRange(range), string.length)
        if end < string.length {
            let enclosing = string.rangeOfComposedCharacterSequence(at: end)
            if enclosing.location < end { end = NSMaxRange(enclosing) }
        }
        return NSRange(location: start, length: max(0, end - start))
    }
}

/// Builds the model's block tree from the text view's flat paragraphs, in order: the
/// quotes each paragraph is in, the code blocks its lines make, and the lists in each quote
/// (`ListTreeBuilder`). A quote opens where a paragraph's quotes first name it and closes
/// where they stop; neighbouring code lines with one number are one code block (171-3).
struct BlockTreeBuilder {
    private final class Frame {
        let number: Int?
        var blocks: [EditableBlock] = []
        var lists = ListTreeBuilder()
        var code: (number: Int, text: String)?
        init(number: Int?) { self.number = number }

        func closeCode() {
            if let code { blocks.append(.codeBlock(EditableCode(code.text))) }
            code = nil
        }

        /// Closes the open code block and lists, so a block can follow them.
        func settle() {
            closeCode()
            blocks.append(contentsOf: lists.finish())
            lists = ListTreeBuilder()
        }
    }

    /// The document, then each quote open now, outermost first.
    private var frames = [Frame(number: nil)]
    /// How many quotes the latest item of each list path is in: a block inside an item
    /// (171-4) is in those, and then in the quotes inside the item.
    private var itemQuotes: [[EditorListLevel]: Int] = [:]

    mutating func add(_ kind: EditorBlockKind, quotes: [Int], inlines: [EditableInline], align: TextAlign? = nil) {
        if case .listItem(let path) = kind { itemQuotes[path.levels] = quotes.count }
        if case .inItem(let levels, let leaf) = kind {
            let outer = min(itemQuotes[levels] ?? quotes.count, quotes.count)
            let frame = enter(Array(quotes.prefix(outer)))
            frame.closeCode()
            frame.lists.addInItem(levels: levels, quotes: Array(quotes.dropFirst(outer))) { $0.add(leaf, quotes: $1, inlines: inlines, align: align) }
            return
        }
        let frame = enter(quotes)
        if kind.isRule {
            frame.settle()
            frame.blocks.append(.horizontalRule)
        } else {
            frame.closeCode()
            frame.lists.add(kind, inlines, align: align)
        }
    }

    mutating func add(_ kind: EditorBlockKind, quotes: [Int], code text: String) {
        if case .inItem(let levels, let leaf) = kind {
            let outer = min(itemQuotes[levels] ?? quotes.count, quotes.count)
            let frame = enter(Array(quotes.prefix(outer)))
            frame.closeCode()
            frame.lists.addInItem(levels: levels, quotes: Array(quotes.dropFirst(outer))) { $0.add(leaf, quotes: $1, code: text) }
            return
        }
        guard let number = kind.codeNumber else { return add(kind, quotes: quotes, inlines: [.text(text, [])]) }
        let frame = enter(quotes)
        if var open = frame.code, open.number == number {
            open.text += "\n" + text
            frame.code = open
        } else {
            frame.settle()
            frame.code = (number, text)
        }
    }

    mutating func finish() -> [EditableBlock] {
        close(downTo: 1)
        frames[0].settle()
        return frames[0].blocks
    }

    /// Closes the quotes this paragraph is not in and opens the ones it is, then returns
    /// the innermost.
    private mutating func enter(_ quotes: [Int]) -> Frame {
        var shared = 0
        while shared < quotes.count, shared + 1 < frames.count, frames[shared + 1].number == quotes[shared] { shared += 1 }
        close(downTo: shared + 1)
        for number in quotes[shared...] {
            frames[frames.count - 1].settle()
            frames.append(Frame(number: number))
        }
        return frames[frames.count - 1]
    }

    private mutating func close(downTo count: Int) {
        while frames.count > count {
            let frame = frames.removeLast()
            frame.settle()
            let parent = frames[frames.count - 1]
            parent.settle()
            if !frame.blocks.isEmpty { parent.blocks.append(.blockquote(frame.blocks)) }
        }
    }
}

/// Builds the model's list tree from the text view's flat paragraphs, in order.
///
/// An item opens the lists of its path that are not open yet. A path that skips a level
/// (an item two levels deeper than the one before it, or a nested item right after a
/// paragraph) cannot come from the engine, which repairs every edit
/// (`EditorEngine.repairNesting`). If one comes anyway, the missing levels are left
/// out, so the model stays one the serializer can write, and the gate would refuse
/// nothing: the item lands as deep as it can.
struct ListTreeBuilder {
    private final class OpenList {
        let level: EditorListLevel
        var items: [EditableListItem] = []
        /// The blocks after the last item's first paragraph that are not nested lists
        /// (171-4), still being built. Moved into the item before a nested list opens
        /// under it, before the next item, and when the list closes.
        var inner: BlockTreeBuilder?
        init(level: EditorListLevel) { self.level = level }

        func flushInner() {
            guard var builder = inner, !items.isEmpty else { inner = nil; return }
            items[items.count - 1].blocks.append(contentsOf: builder.finish())
            inner = nil
        }
    }

    private var blocks: [EditableBlock] = []
    /// The lists open now, outermost first. Each one past the first belongs to the last
    /// item of the list before it.
    private var open: [OpenList] = []
    /// Blocks inside an item whose item is not open. The engine never leaves one
    /// (`EditorEngine.repairNesting`); if one comes anyway it lands as a block of its own.
    private var stray: BlockTreeBuilder?

    mutating func add(_ kind: EditorBlockKind, _ inlines: [EditableInline], align: TextAlign? = nil) {
        flushStray()
        guard case .listItem(let path) = kind else {
            closeAll()
            switch kind {
            case .heading(let level): blocks.append(.heading(level, inlines, align: align))
            default: blocks.append(.paragraph(inlines, align: align))
            }
            return
        }
        // Keep the lists this item shares with the one before it; close the rest.
        var shared = 0
        while shared < open.count, shared < path.depth, open[shared].level == path.levels[shared] { shared += 1 }
        close(downTo: shared)
        // Open the rest. A level that would have no item to hang from is skipped. The
        // first level always opens when nothing is open, so `open` is never empty after.
        for level in path.levels[shared...] {
            if !open.isEmpty, open[open.count - 1].items.isEmpty { continue }
            open.last?.flushInner()
            open.append(OpenList(level: level))
        }
        open[open.count - 1].flushInner()
        open[open.count - 1].items.append(EditableListItem(content: inlines, align: align, checked: path.isTaskItem && path.checked))
    }

    /// Adds a block to the item `levels` names (171-4): closes the lists nested deeper,
    /// then builds it with that item's own blocks, in `quotes`, the quotes inside the item.
    mutating func addInItem(levels: [EditorListLevel], quotes: [Int], _ body: (inout BlockTreeBuilder, [Int]) -> Void) {
        var shared = 0
        while shared < open.count, shared < levels.count, open[shared].level == levels[shared] { shared += 1 }
        guard shared > 0, shared == levels.count, !open[shared - 1].items.isEmpty else {
            closeAll()
            var builder = stray ?? BlockTreeBuilder()
            body(&builder, quotes)
            stray = builder
            return
        }
        flushStray()
        close(downTo: shared)
        let list = open[shared - 1]
        var builder = list.inner ?? BlockTreeBuilder()
        body(&builder, quotes)
        list.inner = builder
    }

    mutating func finish() -> [EditableBlock] {
        closeAll()
        flushStray()
        return blocks
    }

    private mutating func flushStray() {
        guard var builder = stray else { return }
        blocks.append(contentsOf: builder.finish())
        stray = nil
    }

    private mutating func closeAll() { close(downTo: 0) }

    /// Closes open lists until `count` are left. A nested list joins the last item of
    /// the list around it; a top-level list becomes a block.
    private mutating func close(downTo count: Int) {
        while open.count > count {
            let list = open.removeLast()
            list.flushInner()
            let block: EditableBlock = .list(list.level.kind, list.items)
            if let parent = open.last {
                parent.flushInner()
                parent.items[parent.items.count - 1].blocks.append(block)
            } else {
                blocks.append(block)
            }
        }
    }
}
