import SwiftUI
import YidhanCore

/// A note body, read-only, drawn natively from the parsed stored HTML.
///
/// The top level is a `LazyVStack`, so a note of thousands of blocks builds only the
/// blocks on screen. The caller supplies the page colour and the scroll container's
/// surroundings; this view paints only the text.
///
/// Links open through the system only when `LinkPolicy` allows them. Text carries a link
/// only for an allowed target already; the `openURL` check is a second gate, so no other
/// path can open anything.
struct NoteDocumentView: View {
    let document: NoteDocument
    /// Drawn above the body, inside the scroll view, so it scrolls away with the text.
    /// The library's reader passes the note's title here (166-2).
    var header: AnyView?

    var body: some View {
        ScrollView {
            Group {
                if let header {
                    // The blocks stay lazy: a lazy stack inside a plain stack still builds
                    // only what the scroll view shows.
                    VStack(alignment: .leading, spacing: 0) {
                        header.padding(.bottom, 20)
                        NoteBlocksView(blocks: document.blocks, isTopLevel: true)
                    }
                } else {
                    NoteBlocksView(blocks: document.blocks, isTopLevel: true)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 24)
        }
        .environment(\.openURL, OpenURLAction { url in
            LinkPolicy.isOpenable(url) ? .systemAction(url) : .discarded
        })
    }
}

/// A run of sibling blocks with the web's spacing between them.
///
/// On the web, top-level blocks are 1em apart (`.ProseMirror > * + *`) and some blocks add
/// their own margins, which collapse with it. Inside a blockquote or a list item only the
/// blocks' own margins apply, so quoted paragraphs sit together, as on the web.
struct NoteBlocksView: View {
    let blocks: [NoteBlock]
    var isTopLevel = false
    /// Extra space between sibling blocks, in points. A list item passes its line
    /// spacing, since on the web each of its lines keeps its full line height.
    var leading: CGFloat = 0

    @Environment(\.insideTaskList) private var insideTaskList
    /// 1em of note text, scaled with Dynamic Type.
    @ScaledMetric(relativeTo: .body) private var em: CGFloat = ReadingFonts.bodySize

    var body: some View {
        if isTopLevel {
            LazyVStack(alignment: .leading, spacing: 0) { rows }
        } else {
            VStack(alignment: .leading, spacing: 0) { rows }
        }
    }

    private var rows: some View {
        ForEach(blocks.indices, id: \.self) { index in
            NoteBlockView(block: blocks[index])
                // The reader sets Piazzolla through plain fonts (`ReadingFonts`), so the
                // serif's line is set here, wherever the blocks are shown. A code block
                // sets Courier Prime's own line inside.
                .serifLines()
                .padding(.top, index == 0 ? 0 : gap(after: blocks[index - 1], before: blocks[index]))
        }
    }

    private func gap(after previous: NoteBlock, before next: NoteBlock) -> CGFloat {
        let base: CGFloat = isTopLevel ? 1 : 0
        return max(
            base,
            BlockMargins.bottom(previous, insideTaskList: insideTaskList),
            BlockMargins.top(next, insideTaskList: insideTaskList)
        ) * em + leading
    }
}

/// Block margins from src/index.css, in em of note text (1em = 1.2rem = 19.2px there).
enum BlockMargins {
    static func top(_ block: NoteBlock, insideTaskList: Bool = false) -> CGFloat {
        switch block {
        case .heading(let heading):
            switch heading.level {
            case 1: 32 / 19.2
            case 2: 28 / 19.2
            case 3: 24 / 19.2
            default: 0 // 4 to 6 read as paragraphs, as the web editor loads them
            }
        default: vertical(block, insideTaskList: insideTaskList)
        }
    }

    static func bottom(_ block: NoteBlock, insideTaskList: Bool = false) -> CGFloat {
        switch block {
        case .heading(let heading): heading.level <= 3 ? 8 / 19.2 : 0
        default: vertical(block, insideTaskList: insideTaskList)
        }
    }

    private static func vertical(_ block: NoteBlock, insideTaskList: Bool) -> CGFloat {
        switch block {
        // A task list inside another task list: `margin-top/bottom: 0.25rem`.
        case .taskList where insideTaskList: 4 / 19.2
        case .blockquote: 28 / 19.2
        case .codeBlock: 20 / 19.2
        case .horizontalRule: 40 / 19.2
        case .bulletList, .orderedList, .taskList: 12 / 19.2
        default: 0
        }
    }
}

/// One block.
struct NoteBlockView: View {
    let block: NoteBlock
    @Environment(\.noteTextStyle) private var inherited

    var body: some View {
        switch block {
        case .paragraph(let paragraph):
            InlineTextView(content: paragraph.content, style: inherited, align: paragraph.textAlign)
        case .looseInline(let content):
            InlineTextView(content: content, style: inherited, align: nil)
        case .heading(let heading) where heading.level <= 3:
            InlineTextView(content: heading.content, style: .heading(level: heading.level), align: heading.textAlign)
                .accessibilityAddTraits(.isHeader)
                .accessibilityHeading(AccessibilityHeadingLevel(level: heading.level))
        case .heading(let heading):
            // The web editor has levels 1 to 3 and loads h4 to h6 as paragraphs.
            InlineTextView(content: heading.content, style: inherited, align: nil)
        case .blockquote(let quote):
            BlockquoteView(quote: quote)
        case .codeBlock(let code):
            CodeBlockView(code: code)
        case .horizontalRule:
            HorizontalRuleView()
        case .bulletList(let list):
            MarkedListView(kind: .bullet, list: list)
        case .orderedList(let list):
            MarkedListView(kind: .ordered, list: list)
        case .taskList(let list):
            TaskListView(list: list)
        case .container(let container):
            NoteBlocksView(blocks: container.blocks)
        }
    }
}

/// The font, colour and line height note text takes. Blocks inside a blockquote inherit
/// the quote's, as they do through CSS on the web.
struct NoteTextStyle: Sendable {
    var role: ReadingFonts.Role
    var color: Color
    /// Extra space between lines, in points at the default text size. The web's line
    /// heights over a system font's natural one (about 1.2): body 1.75, h1 1.3, h2 1.35,
    /// h3 1.4, blockquote 1.6.
    var lineSpacing: CGFloat

    static let body = NoteTextStyle(role: .body, color: Theme.textNote, lineSpacing: 9)
    static let blockquote = NoteTextStyle(role: .blockquote, color: Theme.textSecondary, lineSpacing: 8)

    static func heading(level: Int) -> NoteTextStyle {
        switch level {
        case 1: NoteTextStyle(role: .heading1, color: Theme.textPrimary, lineSpacing: 3)
        case 2: NoteTextStyle(role: .heading2, color: Theme.textPrimary, lineSpacing: 3)
        default: NoteTextStyle(role: .heading3, color: Theme.textPrimary, lineSpacing: 4)
        }
    }
}

extension EnvironmentValues {
    @Entry var noteTextStyle: NoteTextStyle = .body
}

extension AccessibilityHeadingLevel {
    init(level: Int) {
        switch level {
        case 1: self = .h1
        case 2: self = .h2
        case 3: self = .h3
        case 4: self = .h4
        case 5: self = .h5
        default: self = .h6
        }
    }
}

/// A paragraph-like block's text.
struct InlineTextView: View {
    let content: [NoteInline]
    let style: NoteTextStyle
    let align: TextAlign?

    @Environment(\.noteTextStruck) private var struck
    @Environment(\.readingScale) private var readingScale
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    var body: some View {
        let runs = InlineRun.runs(for: content)
        Group {
            if runs.isEmpty {
                // An empty paragraph is a blank line, as on the web.
                Text(verbatim: " ").accessibilityHidden(true)
            } else if runs.last?.isHardBreak == true {
                // A break at the end of a block still opens a new line on the web.
                Text(InlineText.attributed(runs + [InlineRun(text: " ")], style: style, struck: struck, scale: readingScale))
            } else {
                Text(InlineText.attributed(runs, style: style, struck: struck, scale: readingScale))
            }
        }
        .font(ReadingFonts.font(style.role, scale: readingScale))
        .foregroundStyle(style.color)
        .tint(Theme.accentText)
        .lineSpacing(style.lineSpacing * scale * readingScale)
        .multilineTextAlignment(align?.textAlignment ?? .leading)
        .frame(maxWidth: .infinity, alignment: align?.frameAlignment ?? .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension TextAlign {
    /// SwiftUI's `Text` cannot justify, so justify reads as left aligned.
    var textAlignment: TextAlignment {
        switch self {
        case .left, .justify: .leading
        case .center: .center
        case .right: .trailing
        }
    }

    var frameAlignment: Alignment {
        switch self {
        case .left, .justify: .leading
        case .center: .center
        case .right: .trailing
        }
    }
}

/// `<blockquote>`: a 2pt accent rule at 40% on the left, italic display text in the
/// secondary colour (src/index.css, "Editorial blockquote").
struct BlockquoteView: View {
    let quote: Blockquote

    var body: some View {
        NoteBlocksView(blocks: quote.blocks)
            .environment(\.noteTextStyle, .blockquote)
            .padding(.leading, 24)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(Theme.accent.opacity(0.4))
                    .frame(width: 2)
            }
    }
}

/// `<pre><code>`: the text exactly as stored, never wrapped; long lines scroll sideways,
/// as `overflow-x: auto` does on the web.
struct CodeBlockView: View {
    let code: CodeBlock
    @Environment(\.noteTextStruck) private var struck
    @Environment(\.readingScale) private var readingScale
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    var body: some View {
        ScrollView(.horizontal) {
            Text(verbatim: code.text.isEmpty ? " " : code.text)
                .font(ReadingFonts.font(.codeBlock, scale: readingScale))
                // Courier Prime keeps its own line; the serif's multiple would cut it.
                .naturalLines()
                .foregroundStyle(Theme.textNote)
                .strikethrough(struck)
                .lineSpacing(8 * scale * readingScale)
                .fixedSize(horizontal: true, vertical: true)
                .padding(.vertical, 16)
                .padding(.horizontal, 20)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bgSecondary, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.glassBorder, lineWidth: 1))
    }
}

/// `<hr>`: a short centred hairline, no ornament (DESIGN.md, Texture).
struct HorizontalRuleView: View {
    var body: some View {
        Rectangle()
            .fill(Theme.glassBorder)
            .frame(width: 96, height: 1)
            .frame(maxWidth: .infinity)
            .accessibilityHidden(true)
    }
}
