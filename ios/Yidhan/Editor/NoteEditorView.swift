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

/// Paragraph, headings 1 to 3, bold, italic, line break, undo and redo. Active states
/// use the on-accent pair (DESIGN.md, "Button and accent taxonomy").
struct EditorToolbar: View {
    let controller: NoteEditorController

    var body: some View {
        let inList = controller.currentBlock.isListItem
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                blockButton("P", label: "Paragraph", kind: .paragraph, disabled: inList)
                blockButton("H1", label: "Heading 1", kind: .heading(.one), disabled: inList)
                blockButton("H2", label: "Heading 2", kind: .heading(.two), disabled: inList)
                blockButton("H3", label: "Heading 3", kind: .heading(.three), disabled: inList)
                divider
                markButton(.bold, symbol: "bold", label: "Bold")
                markButton(.italic, symbol: "italic", label: "Italic")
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
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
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
        Rectangle().fill(Theme.glassBorder).frame(width: 1, height: 22).padding(.horizontal, 4)
    }

    private func blockButton(_ title: String, label: String, kind: EditorBlockKind, disabled: Bool) -> some View {
        ToolbarButton(isActive: controller.currentBlock == kind, isDisabled: disabled, label: label) {
            controller.setBlock(kind)
        } content: {
            Text(verbatim: title).font(.system(.subheadline, design: .serif).weight(.semibold))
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
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.4 : 1)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}
