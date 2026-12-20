import SwiftUI
import YidhanCore

// Lists, read-only, styled after src/index.css ("Lists" and "Task Lists").
//
// Spacing: a list item is 0.25rem from the next (a task item 0.35rem). Margins of the
// blocks inside an item collapse through it as they do on the web, so an item that ends
// in a nested list keeps that list's 0.75rem before the next item.

/// List spacing, in em of note text (1em = 19.2px on the web).
enum ListMetrics {
    /// `padding-left: 1.25rem` on `ul` and `ol`; also the indent of a nested task list.
    static let indent: CGFloat = 20 / 19.2
    /// The space between a marker and its item's text: about one space of the marker's
    /// own font, as the web's `::marker` text ("1. ", "• ") leaves.
    static let markerGap: CGFloat = 5 / 19.2
    /// `li { margin: 0.25rem 0 }`.
    static let itemGap: CGFloat = 4 / 19.2
    /// `ul[data-type="taskList"] li { margin: 0.35rem 0; gap: 0.5rem }`.
    static let taskItemGap: CGFloat = 5.6 / 19.2
    static let checkboxGap: CGFloat = 8 / 19.2

    /// Indents and gaps grow with Dynamic Type up to these caps, in points, and no
    /// further. At accessibility sizes an uncapped indent left a list nested five deep
    /// one word wide. At the default size every value is under its cap.
    static func indent(em: CGFloat) -> CGFloat { min(indent * em, 28) }
    static func markerGap(em: CGFloat) -> CGFloat { min(markerGap * em, 8) }
    static func checkboxGap(em: CGFloat) -> CGFloat { min(checkboxGap * em, 10) }

    /// The space above an item: its own margin, or a larger margin collapsing out of the
    /// last block of the item above or the first block of this one.
    static func gap(after previous: [NoteBlock], before next: [NoteBlock], item: CGFloat, insideTaskList: Bool) -> CGFloat {
        max(
            item,
            previous.last.map { BlockMargins.bottom($0, insideTaskList: insideTaskList) } ?? 0,
            next.first.map { BlockMargins.top($0, insideTaskList: insideTaskList) } ?? 0
        )
    }

    /// The web gives every line of an item its full line height, so items, and blocks
    /// inside one item, sit as far apart as wrapped lines do, plus any margin. SwiftUI
    /// adds line spacing only between the lines of one text, so lists add it there.
    static func leading(_ style: NoteTextStyle, em: CGFloat) -> CGFloat {
        style.lineSpacing * em / ReadingFonts.bodySize
    }

    /// The marker sits on the first line's baseline when the item opens with text; beside
    /// a code block or a rule it sits at the top instead.
    static func markerAlignment(for blocks: [NoteBlock]) -> VerticalAlignment {
        switch blocks.first {
        case .codeBlock, .horizontalRule: .top
        default: .firstTextBaseline
        }
    }
}

/// `<ul>` and `<ol>`. Every level is a disc or a decimal, as the web's CSS sets them, and
/// markers take the accent colour. Numbers count from 1: the web sanitizer drops `start`,
/// so stored HTML never carries one.
struct MarkedListView: View {
    enum Kind { case bullet, ordered }

    let kind: Kind
    let list: NoteList

    @Environment(\.noteTextStyle) private var style
    @Environment(\.insideTaskList) private var insideTaskList
    @Environment(\.readingScale) private var readingScale
    @ScaledMetric(relativeTo: .body) private var em: CGFloat = ReadingFonts.bodySize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(list.items.indices, id: \.self) { index in
                let blocks = list.items[index].blocks
                let alignment = ListMetrics.markerAlignment(for: blocks)
                HStack(alignment: alignment, spacing: 0) {
                    // On the first line's baseline the marker takes no height, as the task
                    // box does. Beside a code block or a rule it is top-aligned and keeps
                    // one line of the text's size (see `marker`).
                    marker(index)
                        .frame(height: alignment == .firstTextBaseline ? 0 : nil)
                    NoteBlocksView(blocks: blocks, leading: ListMetrics.leading(style, em: em))
                }
                .padding(.top, index == 0 ? 0 : ListMetrics.gap(
                    after: list.items[index - 1].blocks, before: blocks,
                    item: ListMetrics.itemGap, insideTaskList: insideTaskList
                ) * em + ListMetrics.leading(style, em: em))
            }
        }
    }

    private func label(_ index: Int) -> String {
        switch kind {
        case .bullet: "•"
        case .ordered: "\(index + 1)."
        }
    }

    /// The marker column is as wide as the widest marker in the list, so numbers line up
    /// and "1000." never clips; it is never narrower than the web's indent.
    private func marker(_ index: Int) -> some View {
        // A bullet is the face's own, drawn to Newsreader's disc (`AppFonts.bulletFit`);
        // the editor draws it the same way (`EditorStyle.markerDrawing`).
        let fit = kind == .bullet
            ? AppFonts.bulletFit(face: AppFonts.serifName(bold: style.role.isBold, italic: style.role.isItalic))
            : (scale: 1, drop: 0)
        let size = style.role.baseSize * readingScale * em / ReadingFonts.bodySize
        let labels = ZStack(alignment: .trailing) {
            Text(verbatim: label(list.items.count - 1))
                .baselineOffset(-fit.drop * size)
                .hidden()
                .accessibilityHidden(true)
            Text(verbatim: label(index))
                .baselineOffset(-fit.drop * size)
                .accessibilityLabel(Text(verbatim: kind == .ordered ? "\(index + 1)" : ""))
                .accessibilityHidden(kind == .bullet)
        }
        .font(ReadingFonts.marker(style.role, scale: readingScale * fit.scale))
        .fixedSize()
        // The marker is one line of the text's own size, with that line's baseline,
        // wherever it is aligned: a hidden label at that size sets the height, and the
        // labels sit on its baseline with no height of their own. Without it a bullet
        // beside a code block took the height of its enlarged line.
        return HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(verbatim: "•")
                .font(ReadingFonts.marker(style.role, scale: readingScale))
                .hidden()
                .accessibilityHidden(true)
                .fixedSize()
                .frame(width: 0)
            labels.frame(height: 0)
        }
        .foregroundStyle(Theme.accent)
        .padding(.trailing, ListMetrics.markerGap(em: em))
        .frame(minWidth: ListMetrics.indent(em: em), alignment: .trailing)
    }
}

/// `<ul data-type="taskList">`. Read-only: the box shows the stored state and nothing
/// changes it. A checked item's content is struck through at 60% opacity, as on the web.
struct TaskListView: View {
    let list: TaskList

    @Environment(\.noteTextStyle) private var style
    @Environment(\.noteTextStruck) private var struck
    @Environment(\.insideTaskList) private var insideTaskList
    @ScaledMetric(relativeTo: .body) private var em: CGFloat = ReadingFonts.bodySize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(list.items.indices, id: \.self) { index in
                let item = list.items[index]
                let alignment = ListMetrics.markerAlignment(for: item.blocks)
                HStack(alignment: alignment, spacing: ListMetrics.checkboxGap(em: em)) {
                    // The box is a symbol about 4pt taller than a line of text. On the
                    // first line's baseline it would set the row's height and push task
                    // items apart, so it takes no height there: a zero-height frame keeps
                    // its baseline and its width, and the box draws past the frame, as the
                    // editor draws it in the margin.
                    TaskCheckbox(isChecked: item.isChecked, role: style.role)
                        .frame(height: alignment == .firstTextBaseline ? 0 : nil)
                    NoteBlocksView(blocks: item.blocks, leading: ListMetrics.leading(style, em: em))
                        .environment(\.noteTextStruck, struck || item.isChecked)
                        .opacity(item.isChecked ? 0.6 : 1)
                }
                .padding(.top, index == 0 ? 0 : ListMetrics.gap(
                    after: list.items[index - 1].blocks, before: item.blocks,
                    item: ListMetrics.taskItemGap, insideTaskList: true
                ) * em + ListMetrics.leading(style, em: em))
            }
        }
        // A task list inside another is indented 1.25rem (src/index.css, "Nested task lists").
        .padding(.leading, insideTaskList ? ListMetrics.indent(em: em) : 0)
        .environment(\.insideTaskList, true)
    }
}

/// The task box: an outlined square in the tertiary text colour, or an accent square with
/// a check in the on-accent colour. It is a symbol in the text's font, so it sits on the
/// first line's baseline and scales with Dynamic Type. `TaskListView` keeps it from
/// setting the row's height. VoiceOver reads it as "Task,
/// checked" or "Task, not checked"; it has no button trait because it does nothing.
struct TaskCheckbox: View {
    let isChecked: Bool
    let role: ReadingFonts.Role
    @Environment(\.readingScale) private var readingScale

    var body: some View {
        Group {
            if isChecked {
                Image(systemName: "checkmark.square.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(Theme.onAccent, Theme.accent)
            } else {
                Image(systemName: "square")
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .font(ReadingFonts.font(role, scale: readingScale))
        .fontWeight(.semibold)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "Task"))
        .accessibilityValue(Text(verbatim: isChecked ? "Checked" : "Not checked"))
    }
}

extension EnvironmentValues {
    /// True inside a task list, where a nested task list takes smaller margins and an
    /// indent (`ul[data-type="taskList"] ul[data-type="taskList"]`, a descendant rule).
    @Entry var insideTaskList = false
}
