import SwiftUI
import UIKit
import YidhanCore

/// The note editor: the TextKit 2 text view with a small formatting bar under it.
///
/// The caller makes the controller from an `EditableNote` and keeps it for as long as
/// the note is open. The caller paints the page colour behind this view.
struct NoteEditorView: View {
    let controller: NoteEditorController

    var body: some View {
        NoteTextViewRepresentable(controller: controller)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                EditorToolbar(controller: controller)
            }
            .sheet(item: Binding(get: { controller.linkRequest }, set: { controller.linkRequest = $0 }),
                   onDismiss: controller.linkSheetDismissed) { request in
                LinkSheet(controller: controller, request: request)
                    .privacyCover()
            }
    }
}

/// Hands SwiftUI the controller's own text view. The view is made once, by the
/// controller, so its storage and undo history survive SwiftUI updates.
struct NoteTextViewRepresentable: UIViewRepresentable {
    let controller: NoteEditorController

    func makeUIView(context: Context) -> NoteTextView {
        controller.textView
    }

    func updateUIView(_ view: NoteTextView, context: Context) {}
}

/// Paragraph, headings 1 to 3, bullet and numbered lists, checklists, indent and outdent, bold,
/// italic, underline, strikethrough, inline code, highlight, link, quote, code block, rule,
/// align center, line break, undo and redo. Quote, Code block and Rule (171-3) sit after
/// Link, and Align center (171-4) after Rule.
/// Link (171-2) sits after Highlight and opens the Link sheet; it is on while the caret
/// or selection is on a link.
/// Indent and outdent are Tab and Shift-Tab, for a phone with no keyboard; they work only
/// in a list item. Active states use the on-accent pair (DESIGN.md, "Button and accent
/// taxonomy"). In a list item the paragraph and heading buttons take the item out of
/// its list, as on the web.
///
/// The bar is one row that scrolls sideways (171-1). Every mark keeps its own button,
/// with its on state visible and one tap to toggle, as on the web's toolbar; a format
/// menu would hide which marks are on and take two taps. Each button's hit area is
/// 44 pt square, with the 36 pt chip drawn inside it.
struct EditorToolbar: View {
    let controller: NoteEditorController

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                blockButton("P", label: "Paragraph", kind: .paragraph)
                blockButton("H1", label: "Heading 1", kind: .heading(.one))
                blockButton("H2", label: "Heading 2", kind: .heading(.two))
                blockButton("H3", label: "Heading 3", kind: .heading(.three))
                divider
                listButton(.bullet, symbol: "list.bullet", label: "Bullet list")
                listButton(.ordered, symbol: "list.number", label: "Numbered list")
                listButton(.task, symbol: "checklist", label: "Checklist")
                ToolbarButton(isActive: false, isDisabled: !controller.canIndent, label: "Indent") {
                    controller.press(.tab)
                } content: {
                    Image(systemName: "increase.indent")
                }
                ToolbarButton(isActive: false, isDisabled: !NoteEditorController.inList(controller.currentBlock), label: "Outdent") {
                    controller.press(.shiftTab)
                } content: {
                    Image(systemName: "decrease.indent")
                }
                divider
                markButton(.bold, symbol: "bold", label: "Bold")
                markButton(.italic, symbol: "italic", label: "Italic")
                markButton(.underline, symbol: "underline", label: "Underline")
                markButton(.strike, symbol: "strikethrough", label: "Strikethrough")
                markButton(.code, symbol: "chevron.left.forwardslash.chevron.right", label: "Inline code")
                markButton(.highlight, symbol: "highlighter", label: "Highlight")
                ToolbarButton(isActive: controller.activeMarks.link != nil, isDisabled: false, label: "Link", action: controller.beginLink) {
                    Image(systemName: "link")
                }
                // Quote, Code block and Rule (171-3): on while the caret is in one, as on
                // the web. Rule is off in a list item, where the web cannot put one.
                ToolbarButton(isActive: controller.isInQuote, isDisabled: false, label: "Quote", action: controller.toggleBlockquote) {
                    Image(systemName: "text.quote")
                }
                ToolbarButton(isActive: controller.isInCodeBlock, isDisabled: false, label: "Code block", action: controller.toggleCodeBlock) {
                    Image(systemName: "curlybraces")
                }
                ToolbarButton(isActive: false, isDisabled: !controller.canInsertRule, label: "Rule", action: controller.insertHorizontalRule) {
                    Image(systemName: "minus")
                }
                // Align center (171-4), the one alignment the web's toolbar lists, after its
                // Code block: on while the selection is centred, off in code and on a rule.
                // Left, right and justify are the keyboard's Command-Shift-L, R and J.
                ToolbarButton(isActive: controller.isCentred, isDisabled: !controller.canAlign, label: "Align center", action: controller.toggleCenter) {
                    Image(systemName: "text.aligncenter")
                }
                ToolbarButton(isActive: false, isDisabled: false, label: "Line break", action: controller.insertHardBreak) {
                    Image(systemName: "arrow.turn.down.left")
                }
                divider
                ToolbarButton(isActive: false, isDisabled: !controller.canUndo, label: "Undo", action: controller.undo) {
                    Image(systemName: "arrow.uturn.backward")
                }
                ToolbarButton(isActive: false, isDisabled: !controller.canRedo, label: "Redo", action: controller.redo) {
                    Image(systemName: "arrow.uturn.forward")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 2)
        }
        // The bar's labels stop growing at the first accessibility size, so every
        // command still fits a thumb's width; the note text itself keeps scaling.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .background(Theme.bgSecondary)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.glassBorder).frame(height: 1)
        }
    }

    private var divider: some View {
        Rectangle().fill(Theme.glassBorder).frame(width: 1, height: 22).padding(.horizontal, 2)
    }

    private func listButton(_ kind: EditorListKind, symbol: String, label: String) -> some View {
        ToolbarButton(isActive: controller.currentBlock.enclosingListKind == kind, isDisabled: false, label: label) {
            controller.toggleList(kind)
        } content: {
            Image(systemName: symbol)
        }
    }

    private func blockButton(_ title: String, label: String, kind: EditorBlockKind) -> some View {
        // A heading inside an item (171-4) shows as that heading. Paragraph stays off in
        // an item, as it is in an item's first paragraph.
        let current = controller.currentBlock
        return ToolbarButton(isActive: (kind == .paragraph ? current : current.leafKind) == kind, isDisabled: false, label: label) {
            controller.setBlock(kind)
        } content: {
            Text(verbatim: title).font(SessionFonts.quietButton)
        }
    }

    private func markButton(_ mark: EditableMarks, symbol: String, label: String) -> some View {
        ToolbarButton(isActive: controller.activeMarks.contains(mark), isDisabled: false, label: label) {
            controller.toggleMark(mark)
        } content: {
            Image(systemName: symbol)
        }
    }
}

private struct ToolbarButton<Content: View>: View {
    let isActive: Bool
    let isDisabled: Bool
    let label: String
    let action: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        Button(action: action) {
            content()
                .padding(.horizontal, 6)
                .frame(minWidth: 36, minHeight: 36)
                .foregroundStyle(isActive ? Theme.onAccent : Theme.textSecondary)
                .background(isActive ? Theme.accent : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.4 : 1)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}
