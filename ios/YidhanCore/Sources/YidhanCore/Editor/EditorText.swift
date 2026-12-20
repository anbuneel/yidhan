import Foundation

// The editor's text storage, as plain Foundation, so `swift test` on macOS covers it.
//
// The text view holds one attributed string. Its shape:
//
// - `\n` ends a paragraph. Every block of the model is one paragraph: a paragraph, a
//   heading, or one list item. The last paragraph has no `\n` after it.
// - U+2028 is a hard break (`<br>`).
// - Every character carries `.yidhanBlock`, the kind of the paragraph it is in. A
//   paragraph's kind is read from its `\n`. The last paragraph has none, so its kind is
//   kept beside the string (`EditorEngine.lastBlock`); that is how an empty last heading
//   or list item keeps its type.
// - Text and hard breaks carry `.yidhanMarks` when they have marks, and `.yidhanLink`
//   when they are a link (171-2). A `\n` never carries either.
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

    /// The lists this item is in, outermost first; nil for a paragraph or heading.
    public var listPath: EditorListPath? {
        if case .listItem(let path) = self { return path }
        return nil
    }

    /// A string, so `NSAttributedString` compares runs with `isEqual:` reliably. A list
    /// item is its levels joined by `/`, with `/x` after them when its box is ticked. Only
    /// a task item has a box, so a tick on any other item is never written: an item lifted
    /// out of a checklist leaves its tick behind.
    public var attributeValue: String {
        switch self {
        case .paragraph: "p"
        case .heading(let level): "h\(level.rawValue)"
        case .listItem(let path):
            path.levels.map(\.attributeValue).joined(separator: "/") + (path.isTaskItem && path.checked ? "/x" : "")
        }
    }

    public init?(attributeValue value: String) {
        switch value {
        case "p": self = .paragraph
        case "h1": self = .heading(.one)
        case "h2": self = .heading(.two)
        case "h3": self = .heading(.three)
        default:
            var parts = value.split(separator: "/", omittingEmptySubsequences: false)
            let checked = parts.last == "x"
            if checked { parts.removeLast() }
            var levels: [EditorListLevel] = []
            for part in parts {
                guard let level = EditorListLevel(attributeValue: part) else { return nil }
                levels.append(level)
            }
            guard !levels.isEmpty, !checked || levels[levels.count - 1].kind == .task else { return nil }
            self = .listItem(EditorListPath(levels, checked: checked))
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

    /// What a document looks like in the text view.
    public struct Content {
        public let text: NSAttributedString
        /// The kind of the last paragraph.
        public let lastBlock: EditorBlockKind
        /// Whether an empty text view means no blocks (the `""` note) or one empty
        /// paragraph (`<p></p>`). Both look empty; they are different stored notes.
        public let emptyIsNoBlocks: Bool
        /// The highest list number used, so new lists get fresh numbers.
        public let lastListNumber: Int
    }

    // MARK: Model to text

    public static func content(for document: EditableDocument) -> Content {
        var paragraphs: [(kind: EditorBlockKind, inlines: [EditableInline])] = []
        var list = 0
        // Every list, nested ones too, gets its own number, in document order.
        func flatten(_ items: [EditableListItem], kind: EditorListKind, parents: [EditorListLevel]) {
            list += 1
            let path = parents + [EditorListLevel(kind: kind, number: list)]
            for item in items {
                paragraphs.append((.listItem(EditorListPath(path, checked: kind == .task && item.checked)), item.content))
                for nested in item.lists {
                    flatten(nested.items, kind: nested.kind, parents: path)
                }
            }
        }
        for block in document.blocks {
            switch block {
            case .paragraph(let content):
                paragraphs.append((.paragraph, content))
            case .heading(let level, let content):
                paragraphs.append((.heading(level), content))
            case .bulletList(let items):
                flatten(items, kind: .bullet, parents: [])
            case .orderedList(let items):
                flatten(items, kind: .ordered, parents: [])
            case .taskList(let items):
                flatten(items, kind: .task, parents: [])
            }
        }

        let text = NSMutableAttributedString()
        for (index, paragraph) in paragraphs.enumerated() {
            let block = paragraph.kind.attributeValue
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
            emptyIsNoBlocks: document.blocks.isEmpty,
            lastListNumber: list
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
    public static func document(
        from text: NSAttributedString,
        lastBlock: EditorBlockKind,
        emptyIsNoBlocks: Bool
    ) -> EditableDocument {
        let string = text.string as NSString
        if string.length == 0 {
            switch lastBlock {
            case .paragraph:
                return EditableDocument(blocks: emptyIsNoBlocks ? [] : [.paragraph([])])
            case .heading(let level):
                return EditableDocument(blocks: [.heading(level, [])])
            case .listItem:
                var builder = ListTreeBuilder()
                builder.add(lastBlock, [])
                return EditableDocument(blocks: builder.finish())
            }
        }

        var builder = ListTreeBuilder()
        for paragraph in paragraphs(in: string) {
            let kind = blockKind(of: paragraph, in: text, lastBlock: lastBlock)
            builder.add(kind, inlineContent(of: paragraph.content, in: text))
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
        init(level: EditorListLevel) { self.level = level }
    }

    private var blocks: [EditableBlock] = []
    /// The lists open now, outermost first. Each one past the first belongs to the last
    /// item of the list before it.
    private var open: [OpenList] = []

    mutating func add(_ kind: EditorBlockKind, _ inlines: [EditableInline]) {
        guard case .listItem(let path) = kind else {
            closeAll()
            switch kind {
            case .heading(let level): blocks.append(.heading(level, inlines))
            default: blocks.append(.paragraph(inlines))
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
            open.append(OpenList(level: level))
        }
        open[open.count - 1].items.append(EditableListItem(content: inlines, checked: path.isTaskItem && path.checked))
    }

    mutating func finish() -> [EditableBlock] {
        closeAll()
        return blocks
    }

    private mutating func closeAll() { close(downTo: 0) }

    /// Closes open lists until `count` are left. A nested list joins the last item of
    /// the list around it; a top-level list becomes a block.
    private mutating func close(downTo count: Int) {
        while open.count > count {
            let list = open.removeLast()
            if let parent = open.last {
                let nested = EditableNestedList(kind: list.level.kind, items: list.items)
                parent.items[parent.items.count - 1].lists.append(nested)
            } else {
                switch list.level.kind {
                case .bullet: blocks.append(.bulletList(list.items))
                case .ordered: blocks.append(.orderedList(list.items))
                case .task: blocks.append(.taskList(list.items))
                }
            }
        }
    }
}
