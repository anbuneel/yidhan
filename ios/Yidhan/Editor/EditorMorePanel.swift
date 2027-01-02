import SwiftUI
import UIKit
import YidhanCore

/// Every formatting command a button can run. The bar shows `bar`; the ⋯ panel shows the
/// rest in `groups`, so each command is in exactly one place.
enum EditorCommand: String, CaseIterable, Identifiable {
    case bold, italic, heading1, bulletList, checklist, link, undo
    case underline, strikethrough, highlight, inlineCode
    case paragraph, heading2, heading3, numberedList, quote, codeBlock, alignCenter
    case rule, lineBreak
    case indent, outdent, redo

    var id: Self { self }

    static let bar: [EditorCommand] = [.bold, .italic, .heading1, .bulletList, .checklist, .link, .undo]
    static let groups: [(name: String, commands: [EditorCommand])] = [
        ("Text", [.underline, .strikethrough, .highlight, .inlineCode]),
        ("Blocks", [.paragraph, .heading2, .heading3, .numberedList, .quote, .codeBlock, .alignCenter]),
        ("Insert", [.rule, .lineBreak]),
        ("Edit", [.indent, .outdent, .redo]),
    ]

    var label: String {
        switch self {
        case .bold: "Bold"
        case .italic: "Italic"
        case .heading1: "Heading 1"
        case .bulletList: "Bullet list"
        case .checklist: "Checklist"
        case .link: "Link"
        case .undo: "Undo"
        case .underline: "Underline"
        case .strikethrough: "Strikethrough"
        case .highlight: "Highlight"
        case .inlineCode: "Inline code"
        case .paragraph: "Paragraph"
        case .heading2: "Heading 2"
        case .heading3: "Heading 3"
        case .numberedList: "Numbered list"
        case .quote: "Quote"
        case .codeBlock: "Code block"
        case .alignCenter: "Align center"
        case .rule: "Rule"
        case .lineBreak: "Line break"
        case .indent: "Indent"
        case .outdent: "Outdent"
        case .redo: "Redo"
        }
    }

    /// For the bar. The panel's commands are words.
    var symbol: String {
        switch self {
        case .bold: "bold"
        case .italic: "italic"
        case .bulletList: "list.bullet"
        case .checklist: "checklist"
        case .link: "link"
        case .undo: "arrow.uturn.backward"
        default: ""
        }
    }

    /// The panel stays open after these, which are often pressed twice.
    var keepsPanel: Bool { self == .indent || self == .outdent || self == .redo }

    private var mark: EditableMarks? {
        switch self {
        case .bold: .bold
        case .italic: .italic
        case .underline: .underline
        case .strikethrough: .strike
        case .highlight: .highlight
        case .inlineCode: .code
        default: nil
        }
    }

    private var block: EditorBlockKind? {
        switch self {
        case .paragraph: .paragraph
        case .heading1: .heading(.one)
        case .heading2: .heading(.two)
        case .heading3: .heading(.three)
        default: nil
        }
    }

    private var list: EditorListKind? {
        switch self {
        case .bulletList: .bullet
        case .numberedList: .ordered
        case .checklist: .task
        default: nil
        }
    }

    @MainActor func isActive(_ controller: NoteEditorController) -> Bool {
        if let mark { return controller.activeMarks.contains(mark) }
        if let list { return controller.currentBlock.enclosingListKind == list }
        if let block {
            // A heading inside an item (171-4) shows as that heading. Paragraph stays off
            // in an item, as it is in an item's first paragraph.
            let current = controller.currentBlock
            return (block == .paragraph ? current : current.leafKind) == block
        }
        switch self {
        case .link: return controller.activeMarks.link != nil
        case .quote: return controller.isInQuote
        case .codeBlock: return controller.isInCodeBlock
        case .alignCenter: return controller.isCentred
        default: return false
        }
    }

    @MainActor func isEnabled(_ controller: NoteEditorController) -> Bool {
        switch self {
        case .undo: controller.canUndo
        case .redo: controller.canRedo
        // Indent and Outdent are Tab and Shift-Tab, and work only in a list item.
        case .indent: controller.canIndent
        case .outdent: NoteEditorController.inList(controller.currentBlock)
        // Off in a list item, where the web cannot put a rule.
        case .rule: controller.canInsertRule
        // Off in code and on a rule.
        case .alignCenter: controller.canAlign
        default: true
        }
    }

    @MainActor func run(_ controller: NoteEditorController) {
        if let mark { return controller.toggleMark(mark) }
        if let list { return controller.toggleList(list) }
        // In a list item, a paragraph or heading takes the item out of its list, as on the web.
        if let block { return controller.setBlock(block) }
        switch self {
        case .link: controller.beginLink()
        case .undo: controller.undo()
        case .redo: controller.redo()
        case .quote: controller.toggleBlockquote()
        case .codeBlock: controller.toggleCodeBlock()
        case .alignCenter: controller.toggleCenter()
        case .rule: controller.insertHorizontalRule()
        case .lineBreak: controller.insertHardBreak()
        case .indent: controller.press(.tab)
        case .outdent: controller.press(.shiftTab)
        default: break
        }
    }
}

/// The ⋯ panel: the commands that are not in the bar, as words, in four groups. It stands in
/// the keyboard's place, so the note above does not move. A command brings the keyboard
/// back, except those pressed again and again (`keepsPanel`).
struct EditorMorePanel: View {
    /// Weak: the text view holds the panel, and a closed note must not stay in memory.
    weak var controller: NoteEditorController?

    static func inputView(for controller: NoteEditorController, height: CGFloat) -> UIView {
        let host = UIHostingController(rootView: EditorMorePanel(controller: controller))
        host.view.backgroundColor = EditorStyle.uiColor(Theme.bgSecondary)
        host.view.frame = CGRect(x: 0, y: 0, width: 0, height: height)
        host.view.autoresizingMask = .flexibleWidth
        return host.view
    }

    var body: some View {
        if let controller {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(EditorCommand.groups, id: \.name) { group in
                        HStack(alignment: .top, spacing: 8) {
                            Text(verbatim: group.name)
                                .font(LibraryFonts.date)
                                .foregroundStyle(Theme.textSecondary)
                                .frame(minWidth: 50, minHeight: 44, alignment: .leading)
                                .accessibilityAddTraits(.isHeader)
                            WordRows(spacing: 8) {
                                ForEach(group.commands) { command in word(command, controller) }
                            }
                        }
                    }
                }
                .frame(maxWidth: 560, alignment: .leading)
                .padding(16)
                .frame(maxWidth: .infinity)
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .background(Theme.bgSecondary)
            .accessibilityIdentifier("editor-more-panel")
        }
    }

    private func word(_ command: EditorCommand, _ controller: NoteEditorController) -> some View {
        let isActive = command.isActive(controller)
        let isEnabled = command.isEnabled(controller)
        return Button {
            command.run(controller)
            if !command.keepsPanel { controller.showMoreCommands(false) }
        } label: {
            Text(verbatim: command.label)
                .font(LibraryFonts.hint)
                .foregroundStyle(isActive ? Theme.onAccent : Theme.textPrimary)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(isActive ? Theme.accent : Theme.cardBg, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(isActive ? Color.clear : Theme.glassBorder))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

/// Words in rows, as many as fit in each.
private struct WordRows: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        place(subviews, width: proposal.width ?? .infinity) { _, _ in }
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _ = place(subviews, width: bounds.width) { view, origin in
            view.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func place(_ subviews: Subviews, width: CGFloat, at put: (LayoutSubview, CGPoint) -> Void) -> CGSize {
        var origin = CGPoint.zero
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if origin.x > 0, origin.x + size.width > width {
                origin = CGPoint(x: 0, y: origin.y + rowHeight + spacing)
                rowHeight = 0
            }
            put(view, origin)
            origin.x += size.width + spacing
            widest = max(widest, origin.x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: widest, height: origin.y + rowHeight)
    }
}
