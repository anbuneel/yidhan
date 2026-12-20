import Foundation

// Text alignment (171-4). The web configures Tiptap's TextAlign for paragraphs and
// headings (`RichTextEditor.tsx`), which covers a list item's paragraph and a paragraph in
// a quote too. Its toolbar and slash menu list one command, Align center, a toggle
// (`editorCommands.tsx`); left, right and justify stay reachable by TextAlign's own
// shortcuts, Mod-Shift-L, E, R and J, which set an alignment and never clear one.
//
// The alignment is part of a paragraph's `.yidhanBlock` value (`EditorText.blockValue`),
// so every edit that keeps a paragraph's kind keeps its alignment too, as Tiptap keeps a
// node's attributes. The rules for what an edit does to it are recorded on headless Tiptap
// (`alignEdit/` in `scripts/note-html-corpus.mjs`) and replayed by
// `EditorListCorpusTests`.

extension EditorEngine {
    /// Gives every paragraph and heading the selection touches this alignment, or none:
    /// TextAlign's `setTextAlign` and `unsetTextAlign`, which update the `textAlign`
    /// attribute of each paragraph and heading in the selection. Code and rules have no
    /// alignment and are left alone. Returns whether anything changed.
    @discardableResult
    public func setAlignment(_ align: TextAlign?, for selection: NSRange) -> Bool {
        let targets = selectedParagraphs(selection).filter { blockKind(of: $0).holdsAlignment && self.align(of: $0) != align }
        guard !targets.isEmpty else { return false }
        storage.beginEditing()
        for paragraph in targets {
            setBlock(blockKind(of: paragraph), quotes: quotes(of: paragraph), align: align, of: paragraph)
        }
        storage.endEditing()
        return true
    }

    /// Whether the selection touches a block that can be aligned: the Align center
    /// button is off in code and on a rule, where the web's command does nothing.
    public func canSetAlignment(for selection: NSRange) -> Bool {
        selectedParagraphs(selection).contains { blockKind(of: $0).holdsAlignment }
    }

    /// The Align center button, as `editorCommands.tsx` runs it: when the selection is
    /// centred (`isAlignmentActive`) the alignment is cleared, otherwise it is set to
    /// center. Returns whether anything could change.
    @discardableResult
    public func toggleCenter(for selection: NSRange) -> Bool {
        setAlignment(isAlignmentActive(.center, for: selection) ? nil : .center, for: selection)
    }

    /// Whether the selection is in this alignment, as Tiptap's `isActive({ textAlign })`
    /// decides (`isNodeActive` with no node type): with a caret, whether its block has
    /// it; over a selection, whether the blocks that have it cover the whole selection in
    /// ProseMirror's positions, where every block and every list, item and quote around
    /// one takes a position to open and one to close. So two centred list items selected
    /// together are not "centred": the positions between them belong to the items.
    public func isAlignmentActive(_ align: TextAlign, for selection: NSRange) -> Bool {
        var range = EditorText.graphemeAligned(selection, in: string)
        if range.length > 0, string.character(at: NSMaxRange(range) - 1) == EditorText.paragraphSeparator {
            range.length -= 1
        }
        let first = paragraph(at: range.location)
        let last = paragraph(at: NSMaxRange(range))
        if first == last {
            // Within one block the block covers the whole selection.
            return blockKind(of: first).holdsAlignment && self.align(of: first) == align
        }
        let spans = EditorText.proseMirrorSpans(of: document)
        let paragraphs = EditorText.paragraphs(in: string)
        guard let from = Self.proseMirrorPosition(range.location, paragraphs: paragraphs, spans: spans),
              let to = Self.proseMirrorPosition(NSMaxRange(range), paragraphs: paragraphs, spans: spans),
              to > from else { return false }
        let covered = spans.reduce(0) { sum, span in
            guard span.align == align else { return sum }
            return sum + max(0, min(to, span.start + span.size) - max(from, span.start))
        }
        return covered >= to - from
    }

    /// A text view offset as a ProseMirror position, given every paragraph in order and the
    /// spans `proseMirrorSpans` gives for the same document.
    static func proseMirrorPosition(_ location: Int, paragraphs: [EditorParagraph], spans: [EditorText.ProseMirrorSpan]) -> Int? {
        var index = 0
        for span in spans {
            var lineStart = span.start + 1
            for _ in 0..<span.lines {
                guard index < paragraphs.count else { return nil }
                let paragraph = paragraphs[index]
                if location >= paragraph.content.location, location <= NSMaxRange(paragraph.content) {
                    return span.isLeaf ? span.start : lineStart + (location - paragraph.content.location)
                }
                lineStart += paragraph.content.length + 1
                index += 1
            }
        }
        return nil
    }
}

extension EditorText {
    /// A textblock or a rule as ProseMirror places it: where its node starts, its size,
    /// its alignment, and how many of the text view's paragraphs it is (a code block is
    /// one per line).
    public struct ProseMirrorSpan: Equatable, Sendable {
        public var start: Int
        public var size: Int
        public var align: TextAlign?
        public var lines: Int
        /// A rule: a leaf with no content.
        public var isLeaf: Bool
    }

    /// Every textblock and rule of the document, in order, with ProseMirror's positions:
    /// each paragraph, heading and code block takes one position before its content and
    /// one after it, a rule takes one, and each list, item and quote one to open and one
    /// to close. Text counts in UTF-16 units and a hard break as one, as in the text view.
    public static func proseMirrorSpans(of document: EditableDocument) -> [ProseMirrorSpan] {
        var spans: [ProseMirrorSpan] = []
        var position = 0
        func inlineSize(_ content: [EditableInline]) -> Int {
            content.reduce(0) { sum, inline in
                switch inline {
                case .text(let text, _): sum + (text as NSString).length
                case .hardBreak: sum + 1
                }
            }
        }
        func textblock(_ content: [EditableInline], _ align: TextAlign?) {
            let size = inlineSize(content) + 2
            spans.append(ProseMirrorSpan(start: position, size: size, align: align, lines: 1, isLeaf: false))
            position += size
        }
        func list(_ items: [EditableListItem]) {
            position += 1
            for item in items {
                position += 1
                textblock(item.content, item.align)
                for nested in item.lists { list(nested.items) }
                position += 1
            }
            position += 1
        }
        func walk(_ blocks: [EditableBlock]) {
            for block in blocks {
                switch block {
                case .paragraph(let content, let align), .heading(_, let content, let align):
                    textblock(content, align)
                case .bulletList(let items), .orderedList(let items), .taskList(let items):
                    list(items)
                case .blockquote(let quoted):
                    position += 1
                    walk(quoted)
                    position += 1
                case .codeBlock(let code):
                    let size = (code.text as NSString).length + 2
                    let lines = code.text.components(separatedBy: "\n").count
                    spans.append(ProseMirrorSpan(start: position, size: size, align: nil, lines: lines, isLeaf: false))
                    position += size
                case .horizontalRule:
                    spans.append(ProseMirrorSpan(start: position, size: 1, align: nil, lines: 1, isLeaf: true))
                    position += 1
                }
            }
        }
        walk(document.blocks)
        return spans
    }
}
