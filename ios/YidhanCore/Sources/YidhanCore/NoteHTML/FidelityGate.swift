/// Why a note opens read-only. A closed list: the survey counts by it, and the editor
/// shows "Edit this note on the web" for every case.
///
/// The gate reports the first reason it meets, in document order. A note inside the
/// subset that still fails the byte compare is `notStoredForm`.
public enum ReadOnlyReason: String, CaseIterable, Codable, Sendable {
    /// SwiftSoup could not parse the HTML.
    case unparseable
    /// `<h4>` to `<h6>`. The web editor writes 1 to 3; imports can carry the rest.
    case headingLevel
    /// A `text-align` on a paragraph or heading in a form the web's editor does not write:
    /// it writes exactly `style="text-align: X;"`, X one of left, right, center and
    /// justify (171-4). Any other spelling or value, or a second declaration, is an
    /// import's. A style with no `text-align` in it is `attribute`.
    case textAlign
    /// A list or task item the editor cannot hold: one that does not start with a
    /// paragraph (a heading, a list or bare text first, or nothing), or one holding a
    /// quote with a list in it. Since 171-4 an item holds any other block after its first
    /// paragraph.
    case listItemContent
    /// `<ul></ul>`, `<ol></ol>` or an empty task list. ProseMirror would not keep it.
    case emptyList
    /// A link the web editor would not keep as it is (171-2): no `href`, an empty one, or
    /// one whose scheme Tiptap or the sanitizer refuses (`javascript:`, `data:`), or one
    /// written in a way only an import stores (`LinkHref.isKeptByWeb`). Never editable,
    /// never opened.
    case link
    /// Any element outside the schema: `div`, `span`, `label`, an unknown tag.
    case otherElement
    /// An attribute on an element the editor writes without one.
    case attribute
    /// Text or inline content outside any block.
    case looseContent
    /// Tab, line feed, carriage return or form feed in text, which ProseMirror would
    /// collapse, or U+2028 or U+2029, which the editor uses for line structure. In a code
    /// block, which keeps whitespace, only a carriage return (the web turns it into a line
    /// feed), U+2028 and U+2029.
    case whitespace
    /// Inside the subset, but the serializer does not reproduce the stored bytes: a
    /// `<br />`, `&quot;`, marks in another order, split marks, a dropped attribute,
    /// whitespace between blocks, inline code with another mark on it (the web's editor
    /// drops the other mark; only an import can store both), an empty blockquote or a
    /// `<pre>` with no `<code>` (the web's editor fills both in). Never repaired.
    case notStoredForm
}

/// What the fidelity gate decided for a note.
public enum FidelityResult: Equatable, Sendable {
    /// The note can be edited; the model serializes back to exactly the stored bytes.
    /// A note that ends in an empty heading or list item is editable too: the text view
    /// keeps the last paragraph's kind beside its text (`EditorEngine.lastBlock`), so an
    /// empty last block keeps its type (167-3).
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
        guard NoteHTMLSerializer.serialize(document).utf8.elementsEqual(storedHTML.utf8) else {
            return .readOnly(.notStoredForm)
        }
        return .editable(document)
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
            let (content, align) = try paragraphContent(paragraph)
            return .paragraph(content, align: align)
        case .heading(let heading):
            guard let level = HeadingLevel(rawValue: heading.level) else { throw Refusal(.headingLevel) }
            let align = try alignment(heading.attributes)
            return .heading(level, try inlineContent(heading.content), align: align)
        case .bulletList(let list):
            return .bulletList(try listItems(list))
        case .orderedList(let list):
            return .orderedList(try listItems(list))
        case .taskList(let list):
            return .taskList(try taskItems(list))
        case .blockquote(let quote):
            return .blockquote(try quoteBlocks(quote))
        case .codeBlock(let code):
            return .codeBlock(try codeText(code))
        case .horizontalRule(let attributes):
            if !attributes.isEmpty { throw Refusal(.attribute) }
            return .horizontalRule
        case .container:
            throw Refusal(.otherElement)
        case .looseInline:
            throw Refusal(.looseContent)
        }
    }

    /// A blockquote as the web editor writes it (171-3): no attribute, and at least one
    /// block, each of them editable. The web keeps a quote's `text-align` in the
    /// sanitizer but its editor drops it on load, so a quote with one is an import's.
    private static func quoteBlocks(_ quote: Blockquote) throws(Refusal) -> [EditableBlock] {
        if !quote.attributes.isEmpty { throw Refusal(.attribute) }
        if quote.blocks.isEmpty { throw Refusal(.notStoredForm) }
        var blocks: [EditableBlock] = []
        for block in quote.blocks {
            blocks.append(try editableBlock(block))
        }
        return blocks
    }

    /// A code block as the web editor writes it (171-3): `<pre><code>`, neither with an
    /// attribute. The text keeps its whitespace; a carriage return (which the web's parser
    /// turns into a line feed), U+2028 and U+2029 (which the editor uses for its own line
    /// structure) keep the note read-only. Marks or breaks inside are caught by the byte
    /// compare: the parser reads them as text.
    private static func codeText(_ code: CodeBlock) throws(Refusal) -> EditableCode {
        if !code.preAttributes.isEmpty { throw Refusal(.attribute) }
        guard let codeAttributes = code.codeAttributes else { throw Refusal(.notStoredForm) }
        if !codeAttributes.isEmpty { throw Refusal(.attribute) }
        if code.text.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\u{2028}" || $0 == "\u{2029}" }) {
            throw Refusal(.whitespace)
        }
        return EditableCode(code.text)
    }

    private static func paragraphContent(_ paragraph: Paragraph) throws(Refusal) -> ([EditableInline], TextAlign?) {
        let align = try alignment(paragraph.attributes)
        return (try inlineContent(paragraph.content), align)
    }

    /// A paragraph's or heading's alignment, as the web's editor writes it (171-4): a
    /// `style` and no other attribute, exactly `text-align: X;` (TextAlign's `renderHTML`,
    /// then the sanitizer's normal form). The value is compared as stored, so a spelling
    /// the sanitizer would normalise is refused here rather than by the byte compare.
    private static func alignment(_ attributes: [HTMLAttribute]) throws(Refusal) -> TextAlign? {
        if attributes.contains(where: { $0.name != "style" }) { throw Refusal(.attribute) }
        guard let style = attributes.value(of: "style") else { return nil }
        if let align = TextAlign.allCases.first(where: { $0.storedStyle == style }), attributes.count == 1 { return align }
        // An alignment the editor would have written in its own form; any other style is
        // an attribute the editor never writes.
        throw Refusal(style.lowercased().contains("text-align") ? .textAlign : .attribute)
    }

    private static func listItems(_ list: NoteList) throws(Refusal) -> [EditableListItem] {
        if !list.attributes.isEmpty { throw Refusal(.attribute) }
        if list.items.isEmpty { throw Refusal(.emptyList) }
        var items: [EditableListItem] = []
        for item in list.items {
            if !item.attributes.isEmpty { throw Refusal(.attribute) }
            let (content, align, blocks) = try itemContent(item.blocks)
            items.append(EditableListItem(content: content, align: align, blocks: blocks))
        }
        return items
    }

    /// A checklist (178-2). The `data-type` that made it one is its only attribute; an
    /// item has `data-checked` and `data-type` and no other. Their values, the label, the
    /// box and the `div` are checked by the byte compare, which refuses any form the
    /// serializer does not write.
    private static func taskItems(_ list: TaskList) throws(Refusal) -> [EditableListItem] {
        if list.attributes.contains(where: { $0.name != "data-type" }) { throw Refusal(.attribute) }
        if list.items.isEmpty { throw Refusal(.emptyList) }
        var items: [EditableListItem] = []
        for item in list.items {
            if item.attributes.contains(where: { $0.name != "data-checked" && $0.name != "data-type" }) {
                throw Refusal(.attribute)
            }
            let (content, align, blocks) = try itemContent(item.blocks)
            items.append(EditableListItem(content: content, align: align, blocks: blocks, checked: item.isChecked))
        }
        return items
    }

    /// An item's blocks: a paragraph first, as Tiptap's `paragraph block*` requires, then
    /// any blocks (171-4). The editor's text view holds a quote inside an item only when it
    /// holds no list, so a list in a quote in an item is refused.
    private static func itemContent(_ blocks: [NoteBlock]) throws(Refusal) -> ([EditableInline], TextAlign?, [EditableBlock]) {
        guard case .paragraph(let paragraph)? = blocks.first else { throw Refusal(.listItemContent) }
        let (content, align) = try paragraphContent(paragraph)
        var rest: [EditableBlock] = []
        for block in blocks.dropFirst() {
            let editable = try editableBlock(block)
            if case .blockquote(let quoted) = editable, quoteHoldsList(quoted) { throw Refusal(.listItemContent) }
            rest.append(editable)
        }
        return (content, align, rest)
    }

    private static func quoteHoldsList(_ blocks: [EditableBlock]) -> Bool {
        blocks.contains { block in
            if block.listItems != nil { return true }
            if case .blockquote(let inner) = block { return quoteHoldsList(inner) }
            return false
        }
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
                case .underline: added = .underline
                case .strike: added = .strike
                case .code: added = .code
                case .highlight: added = .highlight
                case .link: added = try link(element.mark)
                case .other: throw Refusal(.otherElement)
                }
                // `<b>`, `<i>`, `<del>` and `<strike>` map to bold, italic and strike
                // here; the serializer writes `<strong>`, `<em>` and `<s>`, so the byte
                // compare refuses them. So does an attribute the parser does not keep,
                // such as a highlight's colour (`data-color`) or a class.
                if element.mark.kind != .link, !element.mark.attributes.isEmpty { throw Refusal(.attribute) }
                let combined = marks.union(added)
                // The web's editor never stores code with another mark (code excludes
                // them all), and the model cannot hold it.
                if combined.contains(.code), combined != .code { throw Refusal(.notStoredForm) }
                try flatten(element.content, marks: combined, into: &result)
            }
        }
    }

    /// A link as the web editor writes it: `target="_blank"`, `rel="noopener noreferrer"`
    /// and an `href` both Tiptap and the sanitizer keep. Any other `target` or `rel` is an
    /// import's or a paste's; the attribute order is the byte compare's to check.
    private static func link(_ mark: InlineMark) throws(Refusal) -> EditableMarks {
        guard let href = mark.attributes.value(of: "href"), LinkHref.isKeptByWeb(href) else { throw Refusal(.link) }
        let expected: [String: String] = ["target": "_blank", "rel": "noopener noreferrer", "href": href]
        guard mark.attributes.count == 3, mark.attributes.allSatisfy({ expected[$0.name] == $0.value }) else {
            throw Refusal(.attribute)
        }
        return .link(href)
    }

    private static func refusedWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "\t", "\n", "\r", "\u{0C}", "\u{2028}", "\u{2029}": true
        default: false
        }
    }
}
