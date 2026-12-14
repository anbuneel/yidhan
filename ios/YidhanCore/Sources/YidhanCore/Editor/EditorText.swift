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
// - Text and hard breaks carry `.yidhanMarks` when they are bold or italic. A `\n`
//   never does.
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
}

/// What one paragraph of the text view is.
public enum EditorBlockKind: Hashable, Sendable {
    case paragraph
    case heading(HeadingLevel)
    /// An item of a bullet list. Items with the same `list` that sit next to each other
    /// are one list; the number only keeps two adjacent lists apart.
    case bulletItem(list: Int)
    case orderedItem(list: Int)

    public var isListItem: Bool {
        switch self {
        case .bulletItem, .orderedItem: true
        case .paragraph, .heading: false
        }
    }

    /// A string, so `NSAttributedString` compares runs with `isEqual:` reliably.
    public var attributeValue: String {
        switch self {
        case .paragraph: "p"
        case .heading(let level): "h\(level.rawValue)"
        case .bulletItem(let list): "ul \(list)"
        case .orderedItem(let list): "ol \(list)"
        }
    }

    public init?(attributeValue value: String) {
        switch value {
        case "p": self = .paragraph
        case "h1": self = .heading(.one)
        case "h2": self = .heading(.two)
        case "h3": self = .heading(.three)
        default:
            let parts = value.split(separator: " ")
            guard parts.count == 2, let list = Int(parts[1]) else { return nil }
            switch parts[0] {
            case "ul": self = .bulletItem(list: list)
            case "ol": self = .orderedItem(list: list)
            default: return nil
            }
        }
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
        for block in document.blocks {
            switch block {
            case .paragraph(let content):
                paragraphs.append((.paragraph, content))
            case .heading(let level, let content):
                paragraphs.append((.heading(level), content))
            case .bulletList(let items):
                list += 1
                paragraphs += items.map { (.bulletItem(list: list), $0.content) }
            case .orderedList(let items):
                list += 1
                paragraphs += items.map { (.orderedItem(list: list), $0.content) }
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
        if !marks.isEmpty { attributes[.yidhanMarks] = NSNumber(value: marks.rawValue) }
        return attributes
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
            case .bulletItem:
                return EditableDocument(blocks: [.bulletList([EditableListItem(content: [])])])
            case .orderedItem:
                return EditableDocument(blocks: [.orderedList([EditableListItem(content: [])])])
            }
        }

        var blocks: [EditableBlock] = []
        var openList: (kind: EditorBlockKind, items: [EditableListItem])?

        func closeList() {
            guard let list = openList else { return }
            switch list.kind {
            case .bulletItem: blocks.append(.bulletList(list.items))
            default: blocks.append(.orderedList(list.items))
            }
            openList = nil
        }

        for paragraph in paragraphs(in: string) {
            let kind = blockKind(of: paragraph, in: text, lastBlock: lastBlock)
            let inlines = inlineContent(of: paragraph.content, in: text)
            switch kind {
            case .paragraph:
                closeList()
                blocks.append(.paragraph(inlines))
            case .heading(let level):
                closeList()
                blocks.append(.heading(level, inlines))
            case .bulletItem, .orderedItem:
                if openList?.kind != kind { closeList() }
                if openList == nil { openList = (kind, []) }
                openList?.items.append(EditableListItem(content: inlines))
            }
        }
        closeList()
        return EditableDocument(blocks: blocks)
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
        guard let number = text.attribute(.yidhanMarks, at: index, effectiveRange: nil) as? NSNumber else { return [] }
        return EditableMarks(rawValue: number.uint8Value)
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
