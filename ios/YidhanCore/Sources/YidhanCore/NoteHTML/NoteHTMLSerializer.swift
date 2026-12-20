/// Writes an `EditableDocument` as the web stores it: what Tiptap's `getHTML()` gives
/// after `sanitizeHtml`, byte for byte. Each rule comes from the web code and is pinned
/// by the corpus (`scripts/note-html-corpus.mjs`, `web-note-html.json`):
///
/// - Blocks (171-3): `<blockquote>` around its blocks, `<pre><code>…</code></pre>` with
///   the code's text escaped as other text is and its whitespace kept, and `<hr>`.
/// - Alignment (171-4): `style="text-align: X;"` on a paragraph or heading, wherever it
///   is, and no attribute for none.
/// - Tags: `<p>`, `<h1>` to `<h3>`, `<ul>`, `<ol>`, `<li><p>…</p></li>`, with nested
///   lists after the item's paragraph (`<li><p>…</p><ul>…</ul></li>`), `<strong>`,
///   `<code>`, `<em>`, `<s>`, `<u>`, `<mark>`, `<a>`, and `<br>` with no slash. No
///   attributes, except on a checklist, which is written exactly as `taskItemOpen` gives
///   it, and on a link, written as `linkOpen` gives it. Nothing between tags.
/// - Text escaping: `&`, `<`, `>` and U+00A0 become `&amp;`, `&lt;`, `&gt;` and
///   `&nbsp;`. Quotes stay as they are. This is the HTML fragment serialization
///   algorithm, which `getHTML()` and DOMPurify both run.
/// - Marks: ProseMirror's `DOMSerializer` opens a text node's marks in the schema's mark
///   order (link, bold, code, italic, strike, underline, highlight), so bold is always
///   outside italic and highlight always innermost. A mark stays open across neighbours
///   that share it. Code never shares a run with another mark.
///
/// `serialize` writes the model exactly; the fidelity gate compares its output with the
/// stored bytes. `serializeForSave` first applies the rules for what iOS writes
/// (`EditableDocument.applyingSaveRules()`); every save from the editor goes through it.
public enum NoteHTMLSerializer {
    /// The model as stored HTML, with no save rules. Opening a note never changes a byte,
    /// so the gate uses this.
    public static func serialize(_ document: EditableDocument) -> String {
        var out = ""
        for block in document.blocks {
            switch block {
            case .paragraph(let content, let align):
                out += openTag("p", align)
                writeInline(content, into: &out)
                out += "</p>"
            case .heading(let level, let content, let align):
                out += openTag("h\(level.rawValue)", align)
                writeInline(content, into: &out)
                out += "</h\(level.rawValue)>"
            case .bulletList(let items):
                writeList(.bullet, items: items, into: &out)
            case .orderedList(let items):
                writeList(.ordered, items: items, into: &out)
            case .taskList(let items):
                writeList(.task, items: items, into: &out)
            case .blockquote(let blocks):
                out += "<blockquote>"
                out += serialize(EditableDocument(blocks: blocks))
                out += "</blockquote>"
            case .codeBlock(let code):
                out += "<pre><code>"
                writeEscaped(code.text, into: &out)
                out += "</code></pre>"
            case .horizontalRule:
                out += "<hr>"
            }
        }
        return out
    }

    /// What iOS saves: the save rules applied, then serialized. The one entry point for
    /// the editor's saves (167-3 onwards).
    public static func serializeForSave(_ document: EditableDocument) -> String {
        serialize(document.applyingSaveRules())
    }

    private static func writeList(_ kind: EditorListKind, items: [EditableListItem], into out: inout String) {
        switch kind {
        case .bullet: out += "<ul>"
        case .ordered: out += "<ol>"
        case .task: out += "<ul data-type=\"taskList\">"
        }
        for item in items {
            out += kind == .task ? taskItemOpen(checked: item.checked) : "<li>"
            out += openTag("p", item.align)
            writeInline(item.content, into: &out)
            out += "</p>"
            for list in item.lists {
                writeList(list.kind, items: list.items, into: &out)
            }
            out += kind == .task ? "</div></li>" : "</li>"
        }
        out += kind == .ordered ? "</ol>" : "</ul>"
    }

    /// A paragraph's or heading's start tag, with its alignment as the web stores it
    /// (171-4): `<p style="text-align: center;">`. No other attribute is ever written.
    static func openTag(_ name: String, _ align: TextAlign?) -> String {
        guard let align else { return "<\(name)>" }
        return "<\(name) style=\"\(align.storedStyle)\">"
    }

    /// The start of a task item as the web stores it: Tiptap's `renderHTML` for TaskItem
    /// (`data-checked` before `data-type`, the box in a label with an empty span, the
    /// content in a div), after `sanitizeHtml`, which writes `checked=""` and adds
    /// `disabled=""` to the box. Pinned by the `checklist/` corpus cases.
    static func taskItemOpen(checked: Bool) -> String {
        checked
            ? "<li data-checked=\"true\" data-type=\"taskItem\"><label><input type=\"checkbox\" checked=\"\" disabled=\"\"><span></span></label><div>"
            : "<li data-checked=\"false\" data-type=\"taskItem\"><label><input type=\"checkbox\" disabled=\"\"><span></span></label><div>"
    }

    /// A link as the web stores it (171-2): Tiptap's default `target` and `rel`, then the
    /// target, after `sanitizeHtml`, which writes `rel="noopener noreferrer"` for any
    /// `target="_blank"`. Pinned by the `link/` and `nested/link-` corpus cases.
    static func linkOpen(href: String) -> String {
        var out = "<a target=\"_blank\" rel=\"noopener noreferrer\" href=\""
        writeEscaped(href, inAttribute: true, into: &out)
        out += "\">"
        return out
    }

    /// The editable marks in the schema's order, outermost first. The link comes before
    /// all of them.
    private static let markOrder: [(mark: EditableMarks, open: String, close: String)] = [
        (.bold, "<strong>", "</strong>"),
        (.code, "<code>", "</code>"),
        (.italic, "<em>", "</em>"),
        (.strike, "<s>", "</s>"),
        (.underline, "<u>", "</u>"),
        (.highlight, "<mark>", "</mark>"),
    ]

    /// ProseMirror's `DOMSerializer.serializeFragment` mark algorithm: keep the longest
    /// prefix of open marks the next node shares, close the rest, open what it adds.
    private static func writeInline(_ content: [EditableInline], into out: inout String) {
        var open: [(mark: EditableMarks, close: String)] = []
        for node in normalized(content) {
            var wanted = markOrder.filter { node.marks.contains($0.mark) }
            if let href = node.marks.link {
                wanted.insert((.link(href), linkOpen(href: href), "</a>"), at: 0)
            }
            var keep = 0
            while keep < open.count, keep < wanted.count, open[keep].mark == wanted[keep].mark {
                keep += 1
            }
            while open.count > keep {
                out += open.removeLast().close
            }
            for entry in wanted[keep...] {
                out += entry.open
                open.append((entry.mark, entry.close))
            }
            switch node {
            case .text(let text, _):
                writeEscaped(text, into: &out)
            case .hardBreak:
                out += "<br>"
            }
        }
        while let entry = open.popLast() {
            out += entry.close
        }
    }

    /// The HTML fragment serialization algorithm's escaping. In an attribute value it
    /// escapes `"` and leaves `<` and `>`, as jsdom does; `LinkHref` keeps targets with
    /// `<` or `>` out of the editor, since newer browsers escape them.
    private static func writeEscaped(_ text: String, inAttribute: Bool = false, into out: inout String) {
        // Scalar by scalar, so no character is recombined or normalised on the way.
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": scalars.append(contentsOf: "&amp;".unicodeScalars)
            case "\"" where inAttribute: scalars.append(contentsOf: "&quot;".unicodeScalars)
            case "<" where !inAttribute: scalars.append(contentsOf: "&lt;".unicodeScalars)
            case ">" where !inAttribute: scalars.append(contentsOf: "&gt;".unicodeScalars)
            case "\u{00A0}": scalars.append(contentsOf: "&nbsp;".unicodeScalars)
            default: scalars.append(scalar)
            }
        }
        out.unicodeScalars.append(contentsOf: scalars)
    }

    /// ProseMirror's own invariants for inline content: no empty text, neighbouring text
    /// with the same marks is one node, and code holds no other mark (its `excludes`).
    static func normalized(_ content: [EditableInline]) -> [EditableInline] {
        var result: [EditableInline] = []
        for node in content {
            guard case .text(let text, let rawMarks) = node else {
                if case .hardBreak(let marks) = node, marks.contains(.code), marks != .code {
                    result.append(.hardBreak(.code))
                } else {
                    result.append(node)
                }
                continue
            }
            let marks: EditableMarks = rawMarks.contains(.code) ? .code : rawMarks
            if text.unicodeScalars.isEmpty { continue }
            if case .text(let previous, let previousMarks)? = result.last, previousMarks == marks {
                var joined = previous
                joined.unicodeScalars.append(contentsOf: text.unicodeScalars)
                result[result.count - 1] = .text(joined, marks)
            } else {
                result.append(.text(text, marks))
            }
        }
        return result
    }
}

extension EditableDocument {
    /// The document as iOS saves it. These rules apply when the writer edits, never when
    /// a note opens, so opening a note changes no byte.
    ///
    /// 1. **It ends in a paragraph.** StarterKit's TrailingNode appends an empty
    ///    paragraph to a document that ends in anything else, on the first transaction,
    ///    and the web then autosaves a note nobody edited. An empty document becomes one
    ///    empty paragraph, which is what the web editor holds for an empty note.
    /// 2. **Spaces survive the web's load.** ProseMirror's parser collapses ASCII
    ///    whitespace: a run becomes one space, and a space at the start of a block, after
    ///    a hard break, after another space, or at the end of a block is dropped. Every
    ///    space it would drop is written as U+00A0 instead, the way a browser keeps
    ///    spaces in HTML, so the web shows what the writer typed and loads it unchanged.
    ///    Tab, line feed, carriage return, form feed, U+2028 and U+2029 become spaces
    ///    first: ProseMirror would collapse the first four, and the editor uses the last
    ///    two for its own line structure.
    /// 3. Inline content is normalized: empty text dropped, same-mark neighbours joined.
    public func applyingSaveRules() -> EditableDocument {
        var blocks = Self.settlingWhitespace(self.blocks)
        if case .paragraph? = blocks.last {} else {
            blocks.append(.paragraph([]))
        }
        return EditableDocument(blocks: blocks)
    }

    /// Rule 2 for every block, inside quotes too. A code block keeps its text as typed:
    /// the web keeps whitespace there (`preserveWhitespace: 'full'`).
    private static func settlingWhitespace(_ blocks: [EditableBlock]) -> [EditableBlock] {
        blocks.map { block -> EditableBlock in
            switch block {
            case .paragraph(let content, let align):
                .paragraph(Self.settlingWhitespace(content), align: align)
            case .heading(let level, let content, let align):
                .heading(level, Self.settlingWhitespace(content), align: align)
            case .bulletList(let items):
                .bulletList(items.map(Self.settlingWhitespace))
            case .orderedList(let items):
                .orderedList(items.map(Self.settlingWhitespace))
            case .taskList(let items):
                .taskList(items.map(Self.settlingWhitespace))
            case .blockquote(let blocks):
                .blockquote(Self.settlingWhitespace(blocks))
            case .codeBlock, .horizontalRule:
                block
            }
        }
    }

    /// Characters a save turns into a space before placing spaces.
    static func becomesSpaceOnSave(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "\t", "\n", "\r", "\u{0C}", "\u{2028}", "\u{2029}": true
        default: false
        }
    }

    private static func settlingWhitespace(_ item: EditableListItem) -> EditableListItem {
        EditableListItem(
            content: settlingWhitespace(item.content),
            align: item.align,
            lists: item.lists.map { EditableNestedList(kind: $0.kind, items: $0.items.map(settlingWhitespace)) },
            checked: item.checked
        )
    }

    private static func settlingWhitespace(_ content: [EditableInline]) -> [EditableInline] {
        let content = NoteHTMLSerializer.normalized(content)
        let endsInText: Bool
        if case .text? = content.last { endsInText = true } else { endsInText = false }

        var result: [EditableInline] = []
        // The scalar before this one in the block; nil at the start and after a break.
        var previous: Unicode.Scalar?
        for (index, node) in content.enumerated() {
            guard case .text(let text, let marks) = node else {
                result.append(node)
                previous = nil
                continue
            }
            let scalars = text.unicodeScalars.map { becomesSpaceOnSave($0) ? " " : $0 }
            let isLastNode = endsInText && index == content.count - 1
            var settled = String.UnicodeScalarView()
            for (position, original) in scalars.enumerated() {
                var scalar = original
                if scalar == " " {
                    let atBlockEnd = isLastNode && position == scalars.count - 1
                    if previous == nil || previous == " " || atBlockEnd {
                        scalar = "\u{00A0}"
                    }
                }
                settled.append(scalar)
                previous = scalar
            }
            result.append(.text(String(settled), marks))
        }
        return result
    }
}
