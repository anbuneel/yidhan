// The part of the note schema the iOS editor edits in v1 (milestone 167): paragraphs,
// empty paragraphs, hard breaks, headings 1 to 3, bullet and ordered lists with one
// paragraph per item, bold and italic.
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

/// A top-level block. There is no nesting: a list item holds one paragraph's content.
public enum EditableBlock: Equatable, Sendable {
    /// `<p>`. Empty content is an empty paragraph, `<p></p>`.
    case paragraph([EditableInline])
    /// `<h1>` to `<h3>`.
    case heading(HeadingLevel, [EditableInline])
    /// `<ul>`. Never empty when it comes from the gate.
    case bulletList([EditableListItem])
    /// `<ol>`, always counted from 1: the web sanitizer drops `start`.
    case orderedList([EditableListItem])
}

/// The heading levels the web editor is configured for (`RichTextEditor.tsx`).
public enum HeadingLevel: Int, CaseIterable, Sendable {
    case one = 1, two = 2, three = 3
}

/// `<li><p>…</p></li>`: Tiptap wraps every item's text in a paragraph.
public struct EditableListItem: Equatable, Sendable {
    public var content: [EditableInline]

    public init(content: [EditableInline]) {
        self.content = content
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
public struct EditableMarks: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let bold = EditableMarks(rawValue: 1 << 0)
    public static let italic = EditableMarks(rawValue: 1 << 1)
}
