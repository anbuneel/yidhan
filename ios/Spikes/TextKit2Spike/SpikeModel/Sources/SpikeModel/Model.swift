// The v1 editing subset, as a tiny model. Spike code: 167-2 replaces it.

/// Inline marks in ProseMirror schema rank. StarterKit registers Bold before Italic, so
/// a run with both serializes as `<strong><em>…</em></strong>`.
public enum Mark: Int, Comparable, Hashable, Sendable, CaseIterable {
    case bold = 0
    case italic = 1

    public static func < (lhs: Mark, rhs: Mark) -> Bool { lhs.rawValue < rhs.rawValue }

    var tag: String {
        switch self {
        case .bold: "strong"
        case .italic: "em"
        }
    }
}

public enum Inline: Equatable, Sendable {
    /// Marks are kept sorted by rank.
    case text(String, marks: [Mark])
    case hardBreak(marks: [Mark])
}

public enum ListKind: String, Equatable, Sendable {
    case bullet = "ul"
    case ordered = "ol"
}

public enum Block: Equatable, Sendable {
    case paragraph([Inline])
    case heading(level: Int, [Inline])
    /// One paragraph per item: Tiptap wraps every item's text in `<p>`.
    case list(ListKind, items: [[Inline]])
}

public struct SpikeDocument: Equatable, Sendable {
    public var blocks: [Block]

    public init(blocks: [Block]) {
        self.blocks = blocks
    }
}

/// Merge adjacent text runs that carry the same marks, as ProseMirror does.
func normalized(_ inlines: [Inline]) -> [Inline] {
    var out: [Inline] = []
    for inline in inlines {
        if case let .text(s, marks) = inline {
            if s.isEmpty { continue }
            if case let .text(prev, prevMarks)? = out.last, prevMarks == marks {
                out[out.count - 1] = .text(prev + s, marks: marks)
                continue
            }
        }
        out.append(inline)
    }
    return out
}
