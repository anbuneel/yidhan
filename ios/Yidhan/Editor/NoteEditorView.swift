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

/// The bar under the note: Bold, Italic, Heading 1, Bullet list, Checklist, Link, Undo and ⋯.
/// The eight fit one row with nothing to scroll. ⋯ puts a panel with every other command in
/// the keyboard's place (`EditorMorePanel`). Active states use the on-accent pair
/// (DESIGN.md, "Button and accent taxonomy"). Each hit area is 44 pt high.
struct EditorToolbar: View {
    let controller: NoteEditorController

    var body: some View {
        HStack(spacing: 0) {
            ForEach(EditorCommand.bar) { command in
                button(command.label, isActive: command.isActive(controller), isDisabled: !command.isEnabled(controller)) {
                    command.run(controller)
                } content: {
                    if command == .heading1 {
                        Text(verbatim: "H1").font(SessionFonts.quietButton)
                    } else {
                        Image(systemName: command.symbol)
                    }
                }
            }
            button("More commands", isActive: controller.showsMoreCommands, isDisabled: false) {
                controller.showMoreCommands(!controller.showsMoreCommands)
            } content: {
                Image(systemName: "ellipsis")
            }
            .accessibilityIdentifier("editor-more")
        }
        .frame(maxWidth: 560)
        .padding(.horizontal, 10)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity)
        // The bar's labels stop growing at the first accessibility size, so all eight
        // still fit; the note text itself keeps scaling.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .background(Theme.bgSecondary)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.glassBorder).frame(height: 1)
        }
    }

    private func button(_ label: String, isActive: Bool, isDisabled: Bool, action: @escaping () -> Void, @ViewBuilder content: () -> some View) -> some View {
        Button(action: action) {
            content()
                .lineLimit(1)
                .frame(minWidth: 36, minHeight: 36)
                .foregroundStyle(isActive ? Theme.onAccent : Theme.textSecondary)
                .background(isActive ? Theme.accent : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.4 : 1)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}
