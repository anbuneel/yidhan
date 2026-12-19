// The part of the note schema the iOS editor edits (milestone 167, and 178 for nesting
// and checklists): paragraphs, empty paragraphs, hard breaks, headings 1 to 3, bullet,
// ordered and task lists whose items hold one paragraph followed by any number of nested
// lists of any of the three kinds, and the marks bold, italic, underline, strike, inline
// code and highlight (171-1).
//
// This is a second model beside `NoteDocument`, not a change to it. `NoteDocument` keeps
// whatever stored HTML holds, so the read-only renderer can draw any note. This model can
// hold only what the editor can write, shaped the way ProseMirror holds it: a text block's
// content is a flat run of text and hard breaks, each with a set of marks. Nested mark
// elements, tag spellings and attributes have no place here, so a model can never carry
// something the serializer cannot write in the web's stored form.
//
// `FidelityGate.check` builds this model from stored HTML. `NoteHTMLSerializer` writes it
// back. Compare documents by their serialized bytes when it matters: `==` here compares
// text by UTF-8 bytes too, but a model and its HTML are what the contract is about.

/// A note body the iOS editor can edit.
public struct EditableDocument: Equatable, Sendable {
    public var blocks: [EditableBlock]

    public init(blocks: [EditableBlock]) {
        self.blocks = blocks
    }
}

/// A top-level block. A list item holds one paragraph's content and the lists nested in it.
public enum EditableBlock: Equatable, Sendable {
    /// `<p>`. Empty content is an empty paragraph, `<p></p>`.
    case paragraph([EditableInline])
    /// `<h1>` to `<h3>`.
    case heading(HeadingLevel, [EditableInline])
    /// `<ul>`. Never empty when it comes from the gate.
    case bulletList([EditableListItem])
    /// `<ol>`, always counted from 1: the web sanitizer drops `start`.
    case orderedList([EditableListItem])
    /// `<ul data-type="taskList">`, a checklist (178-2). Each item carries its tick.
    case taskList([EditableListItem])
}

/// The heading levels the web editor is configured for (`RichTextEditor.tsx`).
public enum HeadingLevel: Int, CaseIterable, Sendable {
    case one = 1, two = 2, three = 3
}

/// `<li><p>…</p></li>`: Tiptap wraps every item's text in a paragraph. Lists nested in
/// the item follow the paragraph: `<li><p>…</p><ul>…</ul><ol>…</ol></li>` (178). Tiptap's
/// list item allows any blocks after its first paragraph; the editor holds only lists
/// there, so a second paragraph, a heading or a quote in an item still opens read-only.
///
/// A task item is the same, in the web's task item form: `<li data-checked="…"
/// data-type="taskItem"><label>…</label><div><p>…</p>…lists…</div></li>` (178-2).
public struct EditableListItem: Equatable, Sendable {
    public var content: [EditableInline]
    /// The lists inside the item, in order. Two neighbours of the same kind stay two lists,
    /// as ProseMirror keeps them.
    public var lists: [EditableNestedList]
    /// Whether the item's box is ticked (`data-checked="true"`). Only an item of a task
    /// list has a box; in a bullet or ordered list this is false and never written.
    public var checked: Bool

    public init(content: [EditableInline], lists: [EditableNestedList] = [], checked: Bool = false) {
        self.content = content
        self.lists = lists
        self.checked = checked
    }
}

/// A bullet, ordered or task list inside a list item. Never empty when it comes from the gate.
public struct EditableNestedList: Equatable, Sendable {
    public var kind: EditorListKind
    public var items: [EditableListItem]

    public init(kind: EditorListKind, items: [EditableListItem]) {
        self.kind = kind
        self.items = items
    }
}

/// Text or a hard break, with its marks. Two neighbours with the same marks are one run
/// to ProseMirror; the serializer joins them, so building them apart is allowed.
public enum EditableInline: Sendable {
    /// Text as the writer typed it. A non-breaking space is U+00A0 here and `&nbsp;` in
    /// HTML. ASCII whitespace other than the space, U+2028 and U+2029 never come from the
    /// gate; `serializeForSave` turns any of them into spaces.
    case text(String, EditableMarks)
    /// `<br>`. A hard break inside bold text carries bold, as it does in ProseMirror.
    case hardBreak(EditableMarks)

    public var marks: EditableMarks {
        switch self {
        case .text(_, let marks), .hardBreak(let marks): marks
        }
    }
}

extension EditableInline: Equatable {
    /// Text compares by UTF-8 bytes. Swift's `String ==` treats a composed and a
    /// decomposed é as equal, and they are different notes.
    public static func == (lhs: EditableInline, rhs: EditableInline) -> Bool {
        switch (lhs, rhs) {
        case let (.text(left, leftMarks), .text(right, rightMarks)):
            leftMarks == rightMarks && left.utf8.elementsEqual(right.utf8)
        case let (.hardBreak(left), .hardBreak(right)):
            left == right
        default:
            false
        }
    }
}

/// The marks of a run. A set, so the order the writer applied them in cannot matter:
/// the serializer writes them in the schema's order.
///
/// Inline code excludes every other mark, as Tiptap's Code mark does (`excludes: "_"`):
/// a run never holds code with anything else. Add a mark with `adding(_:)`, which keeps
/// that rule, never with `union` or `insert`.
public struct EditableMarks: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let bold = EditableMarks(rawValue: 1 << 0)
    public static let italic = EditableMarks(rawValue: 1 << 1)
    /// `<u>` (171-1).
    public static let underline = EditableMarks(rawValue: 1 << 2)
    /// `<s>` (171-1).
    public static let strike = EditableMarks(rawValue: 1 << 3)
    /// `<code>` (171-1). Never with another mark.
    public static let code = EditableMarks(rawValue: 1 << 4)
    /// `<mark>`, with no colour: the web's Highlight is single-colour (171-1).
    public static let highlight = EditableMarks(rawValue: 1 << 5)

    /// Every mark the editor holds, each on its own, in the schema's order (outermost
    /// first): bold, code, italic, strike, underline, highlight.
    public static let schemaOrder: [EditableMarks] = [.bold, .code, .italic, .strike, .underline, .highlight]

    /// These marks with `mark` added, as ProseMirror's `Mark.addToSet` adds one: code
    /// replaces every other mark, and nothing is added to code.
    public func adding(_ mark: EditableMarks) -> EditableMarks {
        if mark == .code { return .code }
        if contains(.code) { return self }
        return union(mark)
    }
}
