import Foundation

/// One block of a note as it is printed, or copied as text: the note's tree flattened to
/// lines of reading order, with what the tree meant kept on each block.
///
/// The app draws these on pages (`NotePDF`), and `NoteCopyText` writes them as plain text
/// for a note the editor does not open. The rules live here so `swift test` covers them.
public struct PrintedBlock: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case paragraph
        /// 1 to 3. Levels 4 to 6 are paragraphs, as the web editor loads them.
        case heading(Int)
        /// Text exactly as stored, newlines included, in one run.
        case code
        case rule
    }

    /// What stands before a list item's first block.
    public enum Marker: Equatable, Sendable {
        case bullet
        /// Counted from 1 in each list: stored HTML has no `start`.
        case number(Int)
        case checkbox(isChecked: Bool)
    }

    public var kind: Kind
    public var runs: [InlineRun]
    /// On the first block of a list item only.
    public var marker: Marker?
    /// How many lists this block is inside.
    public var listDepth: Int
    /// How many quotes this block is inside.
    public var quoteDepth: Int
    /// Inside a checked task: the whole block is struck through, as on the web.
    public var isStruck: Bool
    public var align: TextAlign?

    public init(
        kind: Kind,
        runs: [InlineRun] = [],
        marker: Marker? = nil,
        listDepth: Int = 0,
        quoteDepth: Int = 0,
        isStruck: Bool = false,
        align: TextAlign? = nil
    ) {
        self.kind = kind
        self.runs = runs
        self.marker = marker
        self.listDepth = listDepth
        self.quoteDepth = quoteDepth
        self.isStruck = isStruck
        self.align = align
    }

    public var text: String { runs.map(\.text).joined() }

    /// The note's blocks in reading order. No text is ever left out: a tag this code does
    /// not know keeps its children.
    public static func blocks(of document: NoteDocument) -> [PrintedBlock] {
        var result: [PrintedBlock] = []
        append(document.blocks, in: Context(), to: &result)
        return result
    }

    private struct Context {
        var listDepth = 0
        var quoteDepth = 0
        var isStruck = false
    }

    private static func append(_ blocks: [NoteBlock], in context: Context, to result: inout [PrintedBlock]) {
        func add(_ kind: Kind, _ runs: [InlineRun] = [], align: TextAlign? = nil) {
            result.append(PrintedBlock(
                kind: kind, runs: runs, listDepth: context.listDepth, quoteDepth: context.quoteDepth,
                isStruck: context.isStruck, align: align
            ))
        }
        for block in blocks {
            switch block {
            case .paragraph(let paragraph):
                add(.paragraph, InlineRun.runs(for: paragraph.content), align: paragraph.textAlign)
            case .heading(let heading):
                add(heading.level <= 3 ? .heading(heading.level) : .paragraph, InlineRun.runs(for: heading.content), align: heading.textAlign)
            case .looseInline(let content):
                add(.paragraph, InlineRun.runs(for: content))
            case .codeBlock(let code):
                add(.code, code.text.isEmpty ? [] : [InlineRun(text: code.text)])
            case .horizontalRule:
                add(.rule)
            case .blockquote(let quote):
                var inner = context
                inner.quoteDepth += 1
                append(quote.blocks, in: inner, to: &result)
            case .container(let container):
                append(container.blocks, in: context, to: &result)
            case .bulletList(let list):
                for item in list.items { append(item.blocks, marker: .bullet, in: context, to: &result) }
            case .orderedList(let list):
                for (index, item) in list.items.enumerated() {
                    append(item.blocks, marker: .number(index + 1), in: context, to: &result)
                }
            case .taskList(let list):
                for item in list.items {
                    var inner = context
                    if item.isChecked { inner.isStruck = true }
                    append(item.blocks, marker: .checkbox(isChecked: item.isChecked), in: inner, to: &result)
                }
            }
        }
    }

    private static func append(_ blocks: [NoteBlock], marker: Marker, in context: Context, to result: inout [PrintedBlock]) {
        var inner = context
        inner.listDepth += 1
        var item: [PrintedBlock] = []
        append(blocks, in: inner, to: &item)
        // An empty item, or one that opens with a nested list, keeps its own marker on a
        // line of its own.
        if item.first.map({ $0.marker != nil }) ?? true {
            item.insert(PrintedBlock(kind: .paragraph, listDepth: inner.listDepth, quoteDepth: inner.quoteDepth, isStruck: inner.isStruck), at: 0)
        }
        item[0].marker = marker
        result += item
    }
}
