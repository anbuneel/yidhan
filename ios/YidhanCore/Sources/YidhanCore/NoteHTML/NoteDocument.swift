// The typed model of a note's stored HTML: what `sanitizeHtml` in src/utils/sanitize.ts
// leaves after the web editor's `getHTML()`. The read-only renderer draws it; milestone 167
// adds a serializer that writes it back byte for byte.
//
// The model keeps what the stored HTML carries: every element's tag, the attributes the
// web sanitizer allows (in document order), and text exactly as stored, with entities
// decoded once. Display rules such as whitespace collapsing are applied when reading
// (`InlineRun`), never by changing the model.

/// One attribute as stored. Only names the web sanitizer allows reach the model
/// (`NoteHTMLParser.allowedAttributes`).
public struct HTMLAttribute: Equatable, Hashable, Sendable {
    public var name: String
    public var value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

extension Array where Element == HTMLAttribute {
    /// The value of the first attribute with this name, or nil.
    public func value(of name: String) -> String? {
        first { $0.name == name }?.value
    }
}

/// A whole note body.
public struct NoteDocument: Equatable, Sendable {
    public var blocks: [NoteBlock]

    public init(blocks: [NoteBlock]) {
        self.blocks = blocks
    }
}

/// A block node. The cases follow the web editor's schema (`RichTextEditor.tsx`), plus two
/// for HTML that schema would not produce but the sanitizer lets through.
public enum NoteBlock: Equatable, Sendable {
    /// `<p>`. Empty when the writer left a blank line.
    case paragraph(Paragraph)
    /// `<h1>` to `<h6>`. The web editor is configured for levels 1 to 3; the sanitizer
    /// lets 4 to 6 through, so the parser keeps the level it finds.
    case heading(Heading)
    /// `<blockquote>`, holding blocks.
    case blockquote(Blockquote)
    /// `<pre><code>`.
    case codeBlock(CodeBlock)
    /// `<hr>`.
    case horizontalRule(attributes: [HTMLAttribute])
    /// `<ul>`.
    case bulletList(NoteList)
    /// `<ol>`.
    case orderedList(NoteList)
    /// `<ul data-type="taskList">`.
    case taskList(TaskList)
    /// A block element outside the editor's schema, such as `<div>` or an unknown tag.
    /// Its children are kept, so its text is never lost.
    case container(Container)
    /// Inline content that sits directly in a block container with no `<p>` around it.
    /// The web editor would wrap it in a paragraph; the renderer draws it as one.
    case looseInline([NoteInline])
}

/// Text alignment, as the web sanitizer allows it: `style="text-align: X;"` with X one of
/// four values, on `p`, `h1` to `h3` and `blockquote` only. Any other style is dropped.
public enum TextAlign: String, Equatable, Sendable, CaseIterable {
    case left, right, center, justify

    /// Tags whose `text-align` the sanitizer keeps (`ALLOWED_TEXT_ALIGN_TAGS`).
    public static let allowedTags: Set<String> = ["p", "h1", "h2", "h3", "blockquote"]

    /// The alignment a stored `style` value gives this tag, by the sanitizer's rule:
    /// the whole style must be one `text-align` declaration, case ignored, with an optional
    /// trailing semicolon. Anything else gives nil.
    public init?(style: String?, tag: String) {
        guard let style, Self.allowedTags.contains(tag) else { return nil }
        var rest = Substring(style.trimmingASCIIWhitespace().lowercased())
        guard rest.hasPrefix("text-align") else { return nil }
        rest = rest.dropFirst("text-align".count).drop(while: \.isASCIIWhitespace)
        guard rest.first == ":" else { return nil }
        rest = rest.dropFirst().drop(while: \.isASCIIWhitespace)
        if rest.last == ";" { rest = rest.dropLast() }
        while let last = rest.last, last.isASCIIWhitespace { rest = rest.dropLast() }
        guard let value = TextAlign(rawValue: String(rest)) else { return nil }
        self = value
    }

    /// The `style` value the web stores for this alignment: TextAlign's `renderHTML`
    /// writes `text-align: X`, and the sanitizer rewrites it as `text-align: X;` (171-4).
    public var storedStyle: String { "text-align: \(rawValue);" }
}

public struct Paragraph: Equatable, Sendable {
    public var attributes: [HTMLAttribute]
    public var content: [NoteInline]

    public init(attributes: [HTMLAttribute] = [], content: [NoteInline]) {
        self.attributes = attributes
        self.content = content
    }

    public var textAlign: TextAlign? { TextAlign(style: attributes.value(of: "style"), tag: "p") }
}

public struct Heading: Equatable, Sendable {
    /// 1 to 6, from the tag.
    public var level: Int
    public var attributes: [HTMLAttribute]
    public var content: [NoteInline]

    public init(level: Int, attributes: [HTMLAttribute] = [], content: [NoteInline]) {
        self.level = level
        self.attributes = attributes
        self.content = content
    }

    public var textAlign: TextAlign? { TextAlign(style: attributes.value(of: "style"), tag: "h\(level)") }
}

public struct Blockquote: Equatable, Sendable {
    public var attributes: [HTMLAttribute]
    public var blocks: [NoteBlock]

    public init(attributes: [HTMLAttribute] = [], blocks: [NoteBlock]) {
        self.attributes = attributes
        self.blocks = blocks
    }

    /// Kept because the sanitizer keeps it. The web editor's TextAlign extension covers
    /// headings and paragraphs only, so the web does not apply it, and neither does iOS.
    public var textAlign: TextAlign? { TextAlign(style: attributes.value(of: "style"), tag: "blockquote") }
}

public struct CodeBlock: Equatable, Sendable {
    /// Attributes on `<pre>`.
    public var preAttributes: [HTMLAttribute]
    /// Attributes on the inner `<code>`, or nil when the `<pre>` had no `<code>`.
    public var codeAttributes: [HTMLAttribute]?
    /// The code exactly as stored, entities decoded once, whitespace and newlines kept.
    public var text: String

    public init(preAttributes: [HTMLAttribute] = [], codeAttributes: [HTMLAttribute]? = [], text: String) {
        self.preAttributes = preAttributes
        self.codeAttributes = codeAttributes
        self.text = text
    }
}

public struct NoteList: Equatable, Sendable {
    public var attributes: [HTMLAttribute]
    public var items: [ListItem]

    public init(attributes: [HTMLAttribute] = [], items: [ListItem]) {
        self.attributes = attributes
        self.items = items
    }
}

public struct ListItem: Equatable, Sendable {
    public var attributes: [HTMLAttribute]
    /// Tiptap wraps every item's text in `<p>`, so this is usually one paragraph, and a
    /// nested list after it.
    public var blocks: [NoteBlock]

    public init(attributes: [HTMLAttribute] = [], blocks: [NoteBlock]) {
        self.attributes = attributes
        self.blocks = blocks
    }
}

public struct TaskList: Equatable, Sendable {
    public var attributes: [HTMLAttribute]
    public var items: [TaskItem]

    public init(attributes: [HTMLAttribute] = [], items: [TaskItem]) {
        self.attributes = attributes
        self.items = items
    }
}

/// `<li data-type="taskItem" data-checked="…"><label><input type="checkbox" …><span></span></label><div>…</div></li>`.
public struct TaskItem: Equatable, Sendable {
    /// Attributes on `<li>`, including `data-checked` and `data-type`.
    public var attributes: [HTMLAttribute]
    /// Attributes on the checkbox `<input>`, or nil when there was none.
    public var checkboxAttributes: [HTMLAttribute]?
    /// The item's content, from its `<div>`.
    public var blocks: [NoteBlock]

    public init(attributes: [HTMLAttribute], checkboxAttributes: [HTMLAttribute]?, blocks: [NoteBlock]) {
        self.attributes = attributes
        self.checkboxAttributes = checkboxAttributes
        self.blocks = blocks
    }

    /// Tiptap's rule (`TaskItem.parseHTML`): checked when `data-checked` is empty or "true".
    public var isChecked: Bool {
        let value = attributes.value(of: "data-checked")
        return value == "" || value == "true"
    }
}

public struct Container: Equatable, Sendable {
    public var tag: String
    public var attributes: [HTMLAttribute]
    public var blocks: [NoteBlock]

    public init(tag: String, attributes: [HTMLAttribute] = [], blocks: [NoteBlock]) {
        self.tag = tag
        self.attributes = attributes
        self.blocks = blocks
    }
}

/// An inline node: text, a hard break, or an element wrapping inline content. Nesting is
/// kept as stored, so the order of nested marks survives for the serializer.
public indirect enum NoteInline: Equatable, Sendable {
    /// Text exactly as stored, entities decoded once.
    case text(String)
    /// `<br>`.
    case hardBreak(attributes: [HTMLAttribute])
    /// An inline element and its content.
    case element(InlineElement)
}

public struct InlineElement: Equatable, Sendable {
    public var mark: InlineMark
    public var content: [NoteInline]

    public init(mark: InlineMark, content: [NoteInline]) {
        self.mark = mark
        self.content = content
    }
}

/// What an inline element means. `InlineStyle` combines marks for display.
public struct InlineMark: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case bold, italic, underline, strike, code, highlight, link
        /// `<span>`, `<label>` or an unknown inline tag: no meaning of its own; its
        /// content still shows.
        case other
    }

    public var kind: Kind
    /// The tag as stored, so `<b>` and `<strong>` stay apart.
    public var tag: String
    public var attributes: [HTMLAttribute]

    public init(kind: Kind, tag: String, attributes: [HTMLAttribute] = []) {
        self.kind = kind
        self.tag = tag
        self.attributes = attributes
    }
}

extension StringProtocol {
    func trimmingASCIIWhitespace() -> SubSequence {
        let start = firstIndex { !$0.isASCIIWhitespace } ?? endIndex
        let end = lastIndex { !$0.isASCIIWhitespace }.map(index(after:)) ?? start
        return self[start..<end]
    }
}

extension Character {
    /// HTML's ASCII whitespace: space, tab, line feed, form feed, carriage return.
    var isASCIIWhitespace: Bool {
        self == " " || self == "\t" || self == "\n" || self == "\u{0C}" || self == "\r" || self == "\r\n"
    }
}
