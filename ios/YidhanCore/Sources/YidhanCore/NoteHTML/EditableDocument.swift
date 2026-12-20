// The part of the note schema the iOS editor edits (milestone 167, and 178 for nesting
// and checklists): paragraphs, empty paragraphs, hard breaks, headings 1 to 3, bullet,
// ordered and task lists whose items hold one paragraph followed by any number of nested
// lists of any of the three kinds, the marks bold, italic, underline, strike, inline
// code and highlight (171-1), links (171-2), and blockquotes, code blocks and horizontal
// rules (171-3).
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

/// A block. A list item holds one paragraph's content and the lists nested in it. A
/// blockquote holds blocks of any kind, as the web's `block+` does.
public enum EditableBlock: Equatable, Sendable {
    /// `<p>`. Empty content is an empty paragraph, `<p></p>`. An alignment is written as
    /// `style="text-align: …;"` (171-4); nil writes no attribute.
    case paragraph([EditableInline], align: TextAlign? = nil)
    /// `<h1>` to `<h3>`, with an alignment as a paragraph has one.
    case heading(HeadingLevel, [EditableInline], align: TextAlign? = nil)
    /// `<ul>`. Never empty when it comes from the gate.
    case bulletList([EditableListItem])
    /// `<ol>`, always counted from 1: the web sanitizer drops `start`.
    case orderedList([EditableListItem])
    /// `<ul data-type="taskList">`, a checklist (178-2). Each item carries its tick.
    case taskList([EditableListItem])
    /// `<blockquote>` holding these blocks; never empty when it comes from the gate (171-3).
    case blockquote([EditableBlock])
    /// `<pre><code>…</code></pre>` (171-3): the code exactly as typed, `\n` between lines,
    /// tabs and runs of spaces kept. It holds no marks and no hard breaks. The web's
    /// language attribute never reaches storage: the sanitizer strips its class.
    case codeBlock(EditableCode)
    /// `<hr>` (171-3).
    case horizontalRule
}

/// A code block's text. Compares by UTF-8 bytes, as `EditableInline` does.
public struct EditableCode: Equatable, Sendable {
    public var text: String

    public init(_ text: String) {
        self.text = text
    }

    public static func == (lhs: EditableCode, rhs: EditableCode) -> Bool {
        lhs.text.utf8.elementsEqual(rhs.text.utf8)
    }
}

/// The heading levels the web editor is configured for (`RichTextEditor.tsx`).
public enum HeadingLevel: Int, CaseIterable, Sendable {
    case one = 1, two = 2, three = 3
}

/// `<li><p>…</p></li>`: Tiptap wraps every item's text in a paragraph. Lists nested in
/// the item follow the paragraph: `<li><p>…</p><ul>…</ul><ol>…</ol></li>` (178). Tiptap's
/// list item is `paragraph block*`: after its first paragraph it holds any blocks, and
/// since 171-4 the editor holds them too: paragraphs, headings, code blocks, rules, lists,
/// and quotes holding anything but a list.
///
/// A task item is the same, in the web's task item form: `<li data-checked="…"
/// data-type="taskItem"><label>…</label><div><p>…</p>…lists…</div></li>` (178-2).
public struct EditableListItem: Equatable, Sendable {
    public var content: [EditableInline]
    /// The alignment of the item's paragraph (171-4).
    public var align: TextAlign?
    /// The blocks after the item's first paragraph, in order (171-4): nested lists (two
    /// neighbours of the same kind stay two lists, as ProseMirror keeps them), and any
    /// other block.
    public var blocks: [EditableBlock]
    /// Whether the item's box is ticked (`data-checked="true"`). Only an item of a task
    /// list has a box; in a bullet or ordered list this is false and never written.
    public var checked: Bool

    public init(content: [EditableInline], align: TextAlign? = nil, blocks: [EditableBlock] = [], checked: Bool = false) {
        self.content = content
        self.align = align
        self.blocks = blocks
        self.checked = checked
    }
}

extension EditableBlock {
    /// A list of this kind holding these items.
    public static func list(_ kind: EditorListKind, _ items: [EditableListItem]) -> EditableBlock {
        switch kind {
        case .bullet: .bulletList(items)
        case .ordered: .orderedList(items)
        case .task: .taskList(items)
        }
    }

    /// The kind and items of a list; nil for any other block.
    public var listItems: (kind: EditorListKind, items: [EditableListItem])? {
        switch self {
        case .bulletList(let items): (.bullet, items)
        case .orderedList(let items): (.ordered, items)
        case .taskList(let items): (.task, items)
        default: nil
        }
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
/// a run never holds code with anything else, a link included. Add a mark with
/// `adding(_:)`, which keeps that rule, never with `union` or `insert`.
///
/// A link (171-2) is a mark with a value, its `href`. Two runs with different targets are
/// two links. The six other marks are bits; the link sits beside them, so the set
/// operations below are written out to keep it.
public struct EditableMarks: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8
    /// The link's target, exactly as stored in `href`; nil when the run is not a link.
    public private(set) var link: String?

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
        link = nil
    }

    public init() {
        self.init(rawValue: 0)
    }

    public init(rawValue: UInt8, link: String?) {
        self.rawValue = rawValue
        self.link = link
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

    /// A link to `href` (171-2): `<a target="_blank" rel="noopener noreferrer" href="…">`.
    public static func link(_ href: String) -> EditableMarks {
        EditableMarks(rawValue: 0, link: href)
    }

    /// Every mark the editor holds as a bit, each on its own, in the schema's order
    /// (outermost first): bold, code, italic, strike, underline, highlight. The link is
    /// outermost of all and is not in this list: it carries a value.
    public static let schemaOrder: [EditableMarks] = [.bold, .code, .italic, .strike, .underline, .highlight]

    /// These marks without their link.
    public var withoutLink: EditableMarks { EditableMarks(rawValue: rawValue) }

    /// These marks with this link, or with none.
    public func withLink(_ href: String?) -> EditableMarks {
        EditableMarks(rawValue: rawValue, link: href)
    }

    /// These marks with `mark` added, as ProseMirror's `Mark.addToSet` adds one: code
    /// replaces every other mark, the link included, and nothing is added to code. A link
    /// added replaces the link there was.
    public func adding(_ mark: EditableMarks) -> EditableMarks {
        if mark.contains(.code) { return .code }
        if contains(.code) { return self }
        return union(mark)
    }

    // MARK: Set operations that keep the link

    /// Equal bits and the same link. `OptionSet`'s own `==` compares `rawValue` only, so
    /// it would merge two runs with different links, or a link with plain text.
    public static func == (lhs: EditableMarks, rhs: EditableMarks) -> Bool {
        lhs.rawValue == rhs.rawValue && lhs.link == rhs.link
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(rawValue)
        hasher.combine(link)
    }

    public var isEmpty: Bool { rawValue == 0 && link == nil }

    /// True when every bit of `member` is here, and its link, if it has one, is this link.
    public func contains(_ member: EditableMarks) -> Bool {
        rawValue & member.rawValue == member.rawValue && (member.link == nil || member.link == link)
    }

    /// The bits of both; the other's link where it has one, else this one's.
    public func union(_ other: EditableMarks) -> EditableMarks {
        EditableMarks(rawValue: rawValue | other.rawValue, link: other.link ?? link)
    }

    /// The bits in both; the link only when both have the same one.
    public func intersection(_ other: EditableMarks) -> EditableMarks {
        EditableMarks(rawValue: rawValue & other.rawValue, link: link == other.link ? link : nil)
    }

    public func symmetricDifference(_ other: EditableMarks) -> EditableMarks {
        let keptLink: String? = switch (link, other.link) {
        case (let mine?, nil): mine
        case (nil, let theirs?): theirs
        case (let mine?, let theirs?) where mine != theirs: mine
        default: nil
        }
        return EditableMarks(rawValue: rawValue ^ other.rawValue, link: keptLink)
    }

    /// Without the bits of `other`, and without the link when `other` has one.
    public func subtracting(_ other: EditableMarks) -> EditableMarks {
        EditableMarks(rawValue: rawValue & ~other.rawValue, link: other.link == nil ? link : nil)
    }

    public mutating func formUnion(_ other: EditableMarks) { self = union(other) }
    public mutating func formIntersection(_ other: EditableMarks) { self = intersection(other) }
    public mutating func formSymmetricDifference(_ other: EditableMarks) { self = symmetricDifference(other) }
    public mutating func subtract(_ other: EditableMarks) { self = subtracting(other) }

    @discardableResult
    public mutating func insert(_ newMember: EditableMarks) -> (inserted: Bool, memberAfterInsert: EditableMarks) {
        if contains(newMember) { return (false, newMember) }
        formUnion(newMember)
        return (true, newMember)
    }

    @discardableResult
    public mutating func remove(_ member: EditableMarks) -> EditableMarks? {
        let present = intersection(member)
        subtract(member)
        return present.isEmpty ? nil : present
    }

    @discardableResult
    public mutating func update(with newMember: EditableMarks) -> EditableMarks? {
        let present = intersection(newMember)
        formUnion(newMember)
        return present.isEmpty ? nil : present
    }
}
