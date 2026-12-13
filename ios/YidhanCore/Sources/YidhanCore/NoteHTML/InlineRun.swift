/// A stretch of a block's text as the reader sees it, with the marks around it.
///
/// `InlineRun.runs(for:)` flattens a block's inline tree and applies the whitespace rules
/// ProseMirror applies when the web editor loads stored HTML, so a note reads the same on
/// both: runs of ASCII whitespace collapse to one space, and a space at the start of a
/// block, after a hard break, after another space, or at the end of the block is dropped.
/// Non-breaking spaces are text and stay. The model is not changed; this is display only.
public struct InlineRun: Equatable, Sendable {
    /// The text to show. A hard break is a run of its own whose text is "\n".
    public var text: String
    /// The marks around this text, outermost first.
    public var marks: [InlineMark]

    /// True for a run made from `<br>`.
    public private(set) var isHardBreak: Bool

    public init(text: String, marks: [InlineMark] = [], isHardBreak: Bool = false) {
        self.text = text
        self.marks = marks
        self.isHardBreak = isHardBreak
    }

    /// The display runs of a block's inline content.
    public static func runs(for content: [NoteInline]) -> [InlineRun] {
        var raw: [InlineRun] = []
        flatten(content, marks: [], into: &raw)

        var result: [InlineRun] = []
        // True at the start of the block, after a hard break, and after text that ended
        // in a collapsed space: a leading space there is dropped.
        var dropLeadingSpace = true
        for run in raw {
            if run.isHardBreak {
                result.append(run)
                dropLeadingSpace = true
                continue
            }
            var text = collapseWhitespace(run.text)
            if dropLeadingSpace, text.first == " " { text.removeFirst() }
            guard !text.isEmpty else { continue }
            dropLeadingSpace = text.last == " "
            result.append(InlineRun(text: text, marks: run.marks))
        }
        // A trailing space at the end of the block is dropped.
        if let last = result.indices.last, !result[last].isHardBreak, result[last].text.last == " " {
            result[last].text.removeLast()
            if result[last].text.isEmpty { result.removeLast() }
        }
        return result
    }

    /// The block's display text with marks ignored; a hard break is "\n".
    public static func plainText(for content: [NoteInline]) -> String {
        runs(for: content).map(\.text).joined()
    }

    private static func flatten(_ content: [NoteInline], marks: [InlineMark], into runs: inout [InlineRun]) {
        for node in content {
            switch node {
            case .text(let text):
                runs.append(InlineRun(text: text, marks: marks))
            case .hardBreak:
                runs.append(InlineRun(text: "\n", marks: marks, isHardBreak: true))
            case .element(let element):
                flatten(element.content, marks: marks + [element.mark], into: &runs)
            }
        }
    }

    private static func collapseWhitespace(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        var inSpace = false
        for character in text {
            if character.isASCIIWhitespace {
                if !inSpace { result.append(" ") }
                inSpace = true
            } else {
                result.append(character)
                inSpace = false
            }
        }
        return result
    }
}
