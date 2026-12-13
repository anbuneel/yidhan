/// Why a note opens read-only. A closed list: the survey counts by it, and the editor
/// shows "Edit this note on the web" for every case.
///
/// The gate reports the first reason it meets, in document order. A note inside the
/// subset that still fails the byte compare is `notStoredForm`.
public enum ReadOnlyReason: String, CaseIterable, Codable, Sendable {
    /// SwiftSoup could not parse the HTML.
    case unparseable
    case taskList
    case codeBlock
    case blockquote
    case horizontalRule
    /// `<h4>` to `<h6>`. The web editor writes 1 to 3; imports can carry the rest.
    case headingLevel
    /// `style="text-align: …"` on a paragraph or heading.
    case textAlign
    /// A list inside a list item, of any kind.
    case nestedList
    /// A list item that is not exactly one paragraph: two paragraphs, a heading, a
    /// blockquote, bare text, or nothing.
    case listItemContent
    /// `<ul></ul>` or `<ol></ol>`. ProseMirror would not keep it.
    case emptyList
    case underline
    case strike
    /// The `code` mark.
    case inlineCode
    case link
    case highlight
    /// Any element outside the schema: `div`, `span`, `label`, an unknown tag.
    case otherElement
    /// An attribute on an element the editor writes without one.
    case attribute
    /// Text or inline content outside any block.
    case looseContent
    /// Tab, line feed, carriage return or form feed in text, which ProseMirror would
    /// collapse, or U+2028 or U+2029, which the editor uses for line structure.
    case whitespace
    /// The note ends in an empty heading or an empty list item. The text view keeps a
    /// block's type on the character that ends it, so an empty last block has nowhere to
    /// keep it (167-1 RESULTS.md, finding 4). The web writes these only through imports:
    /// on any edit TrailingNode adds a paragraph after them.
    case endsInEmptyBlock
    /// Inside the subset, but the serializer does not reproduce the stored bytes: a
    /// `<br />`, `&quot;`, marks in another order, split marks, a dropped attribute,
    /// whitespace between blocks. Never repaired.
    case notStoredForm
}

/// What the fidelity gate decided for a note.
public enum FidelityResult: Equatable, Sendable {
    /// The note can be edited; the model serializes back to exactly the stored bytes.
    case editable(EditableDocument)
    /// The note opens read-only and is never saved from iOS.
    case readOnly(ReadOnlyReason)
}

/// The fidelity gate (plan, milestone 167): a note is editable only when it uses nothing
/// outside the v1 subset and parse-then-serialize gives the same UTF-8 bytes. This is the
/// locked-note rule again: never save over content you could not read whole.
///
/// The comparison is serializer output against the stored string, never a SwiftSoup
/// re-print: SwiftSoup decodes entities and normalises markup as it parses.
public enum FidelityGate {
    public static func check(_ storedHTML: String) -> FidelityResult {
        let parsed: NoteDocument
        do {
            parsed = try NoteHTMLParser.parse(storedHTML)
        } catch {
            return .readOnly(.unparseable)
        }
        let document: EditableDocument
        do {
            document = try EditableConversion.document(from: parsed)
        } catch {
            return .readOnly(error.reason)
        }
        if endsInEmptyBlock(document) {
            return .readOnly(.endsInEmptyBlock)
        }
        guard NoteHTMLSerializer.serialize(document).utf8.elementsEqual(storedHTML.utf8) else {
            return .readOnly(.notStoredForm)
        }
        return .editable(document)
    }

    private static func endsInEmptyBlock(_ document: EditableDocument) -> Bool {
        switch document.blocks.last {
        case .heading(_, let content)?:
            content.isEmpty
        case .bulletList(let items)?, .orderedList(let items)?:
            items.last?.content.isEmpty ?? false
        default:
            false
        }
    }
}

/// Converts the whole-schema model into the editable one, or names what stops it.
/// Anything the whole-schema parser drops on the way (an attribute the sanitizer would
/// not allow, a comment, whitespace between blocks) is caught by the byte compare after.
enum EditableConversion {
    struct Refusal: Error {
        let reason: ReadOnlyReason
        init(_ reason: ReadOnlyReason) { self.reason = reason }
    }

    static func document(from parsed: NoteDocument) throws(Refusal) -> EditableDocument {
        var blocks: [EditableBlock] = []
        for block in parsed.blocks {
            blocks.append(try editableBlock(block))
        }
        return EditableDocument(blocks: blocks)
    }

    private static func editableBlock(_ block: NoteBlock) throws(Refusal) -> EditableBlock {
        switch block {
        case .paragraph(let paragraph):
            return .paragraph(try paragraphContent(paragraph))
        case .heading(let heading):
            guard let level = HeadingLevel(rawValue: heading.level) else { throw Refusal(.headingLevel) }
            if heading.textAlign != nil { throw Refusal(.textAlign) }
            if !heading.attributes.isEmpty { throw Refusal(.attribute) }
            return .heading(level, try inlineContent(heading.content))
        case .bulletList(let list):
            return .bulletList(try listItems(list))
        case .orderedList(let list):
            return .orderedList(try listItems(list))
        case .taskList:
            throw Refusal(.taskList)
        case .codeBlock:
            throw Refusal(.codeBlock)
        case .blockquote:
            throw Refusal(.blockquote)
        case .horizontalRule:
            throw Refusal(.horizontalRule)
        case .container:
            throw Refusal(.otherElement)
        case .looseInline:
            throw Refusal(.looseContent)
        }
    }

    private static func paragraphContent(_ paragraph: Paragraph) throws(Refusal) -> [EditableInline] {
        if paragraph.textAlign != nil { throw Refusal(.textAlign) }
        if !paragraph.attributes.isEmpty { throw Refusal(.attribute) }
        return try inlineContent(paragraph.content)
    }

    private static func listItems(_ list: NoteList) throws(Refusal) -> [EditableListItem] {
        if !list.attributes.isEmpty { throw Refusal(.attribute) }
        if list.items.isEmpty { throw Refusal(.emptyList) }
        var items: [EditableListItem] = []
        for item in list.items {
            if !item.attributes.isEmpty { throw Refusal(.attribute) }
            let hasList = item.blocks.contains { block in
                switch block {
                case .bulletList, .orderedList, .taskList: true
                default: false
                }
            }
            if hasList { throw Refusal(.nestedList) }
            guard item.blocks.count == 1, case .paragraph(let paragraph) = item.blocks[0] else {
                throw Refusal(.listItemContent)
            }
            items.append(EditableListItem(content: try paragraphContent(paragraph)))
        }
        return items
    }

    private static func inlineContent(_ content: [NoteInline]) throws(Refusal) -> [EditableInline] {
        var result: [EditableInline] = []
        try flatten(content, marks: [], into: &result)
        return NoteHTMLSerializer.normalized(result)
    }

    private static func flatten(_ content: [NoteInline], marks: EditableMarks, into result: inout [EditableInline]) throws(Refusal) {
        for node in content {
            switch node {
            case .text(let text):
                if text.unicodeScalars.contains(where: refusedWhitespace) { throw Refusal(.whitespace) }
                result.append(.text(text, marks))
            case .hardBreak(let attributes):
                if !attributes.isEmpty { throw Refusal(.attribute) }
                result.append(.hardBreak(marks))
            case .element(let element):
                let added: EditableMarks
                switch element.mark.kind {
                case .bold: added = .bold
                case .italic: added = .italic
                case .underline: throw Refusal(.underline)
                case .strike: throw Refusal(.strike)
                case .code: throw Refusal(.inlineCode)
                case .highlight: throw Refusal(.highlight)
                case .link: throw Refusal(.link)
                case .other: throw Refusal(.otherElement)
                }
                // `<b>` and `<i>` map to bold and italic here; the serializer writes
                // `<strong>` and `<em>`, so the byte compare refuses them.
                if !element.mark.attributes.isEmpty { throw Refusal(.attribute) }
                try flatten(element.content, marks: marks.union(added), into: &result)
            }
        }
    }

    private static func refusedWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "\t", "\n", "\r", "\u{0C}", "\u{2028}", "\u{2029}": true
        default: false
        }
    }
}
