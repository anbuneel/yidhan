import SpikeModel
import SwiftUI
import UIKit

// Launch arguments, for UI tests and manual runs:
//   -sample <id>               a sample from Samples (default: "demo")
//   -smartPunctuation off      turn off smart quotes and dashes (default: iOS default)
//   -caret <n>                 focus the editor with the caret at UTF-16 offset n

@main
struct TextKit2SpikeApp: App {
    var body: some Scene {
        WindowGroup {
            SpikeScreen()
        }
    }
}

@MainActor
@Observable
final class SpikeState {
    let editor = SpikeEditor()
    var sampleID: String
    var status = ""
    var html = ""

    static let demo = Sample(
        id: "demo",
        html: "<h1>Lists and breaks</h1><p>A paragraph with <strong>bold</strong>, <em>italic</em> and a hard<br>break.</p><h2>Bullets</h2><ul><li><p>First item</p></li><li><p>Second item with<br>a hard break</p></li><li><p>Third</p></li></ul><h3>Steps</h3><ol><li><p>One</p></li><li><p>Two</p></li><li><p>Three</p></li></ol><p></p>"
    )

    init() {
        let args = UserDefaults.standard
        sampleID = args.string(forKey: "sample") ?? "demo"
        if args.string(forKey: "smartPunctuation") == "off" {
            editor.textView.smartQuotesType = .no
            editor.textView.smartDashesType = .no
        }
        editor.onChange = { [weak self] in self?.refresh() }
        load(sampleID)
    }

    func load(_ id: String) {
        sampleID = id
        let sample = id == "demo" ? Self.demo : Samples.named(id) ?? Self.demo
        editor.load(html: sample.html)
    }

    /// Focus with the caret where -caret says. Needs the view in a window, so it runs
    /// after the screen appears.
    func focusFromLaunchArguments() {
        guard let caret = UserDefaults.standard.string(forKey: "caret").flatMap(Int.init) else { return }
        editor.textView.becomeFirstResponder()
        editor.textView.selectedRange = NSRange(location: min(caret, editor.textView.textStorage.length), length: 0)
    }

    func refresh() {
        if let reason = editor.notEditableReason {
            status = "not editable: \(reason)"
        } else {
            status = editor.isChanged ? "editable · changed" : "editable · unchanged"
        }
        html = editor.currentHTML
    }
}

struct SpikeScreen: View {
    @State private var state = SpikeState()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Menu(state.sampleID) {
                    Button("demo") { state.load("demo") }
                    Button("long") { state.load("long") }
                    ForEach(Samples.editable + Samples.notEditable) { sample in
                        Button(sample.id) { state.load(sample.id) }
                    }
                }
                .accessibilityIdentifier("samplePicker")
                Spacer()
                Text(state.status)
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
                    .accessibilityIdentifier("status")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            toolbar
            SpikeEditorView(editor: state.editor)
            Text(state.html)
                .font(.caption2.monospaced())
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .accessibilityIdentifier("html")
        }
        .background(Theme.bgPrimary)
        .tint(Theme.accent)
        .task {
            try? await Task.sleep(for: .milliseconds(300))
            state.focusFromLaunchArguments()
        }
    }

    private var toolbar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                button("P", id: "blockP") { state.editor.setBlockType("p") }
                button("H1", id: "blockH1") { state.editor.setBlockType("h1") }
                button("H2", id: "blockH2") { state.editor.setBlockType("h2") }
                button("H3", id: "blockH3") { state.editor.setBlockType("h3") }
                button("•", id: "blockUL") { state.editor.setBlockType("ul") }
                button("1.", id: "blockOL") { state.editor.setBlockType("ol") }
                button("B", id: "markBold") { state.editor.toggleMark(.spikeBold) }
                button("I", id: "markItalic") { state.editor.toggleMark(.spikeItalic) }
                button("↵", id: "hardBreak") { state.editor.insertHardBreak() }
                button("⇤", id: "outdent") { state.editor.shiftTab() }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
        }
    }

    private func button(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.body.weight(.semibold))
            .accessibilityIdentifier(id)
    }
}

struct SpikeEditorView: UIViewRepresentable {
    let editor: SpikeEditor

    func makeUIView(context: Context) -> SpikeTextView { editor.textView }
    func updateUIView(_ uiView: SpikeTextView, context: Context) {}
}
