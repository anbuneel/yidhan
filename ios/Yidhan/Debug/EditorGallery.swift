#if DEBUG
import SwiftUI
import YidhanCore

/// A debug-only screen that opens the editor on the renderer's fixtures, so the editor
/// can be judged before sign-in and the store exist. Compiled out of release builds.
///
///     xcrun simctl launch booted com.yidhan.app -EditorGallery
///     xcrun simctl launch booted com.yidhan.app -EditorGallery -EditorFixture mixed
///
/// Add `-EditorCaretAtEnd` to focus the editor with the caret at the end of the note,
/// and `-EditorHideReadout` to hide the debug readout for screenshots.
///
/// The readout under the editor shows whether the note has changed and what
/// `serializeForSave` would write now. Nothing is saved anywhere.
///
/// `-EditorSelfCheck` runs `EditorSelfCheck` on a real text view instead, prints the
/// result and exits.
struct EditorGallery: View {
    static var isRequested: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("-EditorGallery") || arguments.contains("-EditorSelfCheck")
    }

    @State private var path: [String] = EditorGallery.argument(after: "-EditorFixture").map { [$0] } ?? []

    var body: some View {
        if ProcessInfo.processInfo.arguments.contains("-EditorSelfCheck") {
            EditorSelfCheckScreen()
        } else {
            NavigationStack(path: $path) {
                List(RendererFixtures.names, id: \.self) { name in
                    NavigationLink(name, value: name)
                }
                .navigationTitle("Editor fixtures")
                .navigationDestination(for: String.self) { name in
                    EditorFixtureScreen(name: name)
                }
            }
        }
    }

    static func argument(after flag: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }
}

struct EditorFixtureScreen: View {
    let name: String
    @State private var opening: Result<NoteOpening, Error>?

    var body: some View {
        Group {
            switch opening {
            case .success(.editable(let note))?:
                EditorWithReadout(note: note)
            case .success(.readOnly(let reason))?:
                // A read-only note has no `EditableNote`, so it cannot reach the editor.
                Text(verbatim: "Read-only: \(reason.rawValue). Edit this note on the web.")
                    .foregroundStyle(Theme.textSecondary)
                    .padding()
            case .failure(let error)?:
                Text(verbatim: "Could not load \(name): \(error)")
                    .foregroundStyle(Theme.error)
                    .padding()
            case nil:
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.cardBg)
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            opening = Result { FidelityGate.open(try RendererFixtures.html(named: name)) }
        }
    }
}

private struct EditorWithReadout: View {
    @State private var controller: NoteEditorController
    @State private var readout = Readout(changed: false, html: "")
    private let showsReadout = !ProcessInfo.processInfo.arguments.contains("-EditorHideReadout")

    struct Readout: Equatable {
        var changed: Bool
        var html: String
    }

    init(note: EditableNote) {
        _controller = State(initialValue: NoteEditorController(note: note))
    }

    var body: some View {
        VStack(spacing: 0) {
            if showsReadout {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: readout.changed ? "Changed" : "Unchanged")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(readout.changed ? Theme.statusComing : Theme.success)
                        .accessibilityIdentifier("editor-changed")
                    ScrollView {
                        Text(verbatim: readout.html)
                            .font(.caption2.monospaced())
                            .foregroundStyle(Theme.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("editor-save-output")
                    }
                    .frame(maxHeight: 72)
                }
                .padding(8)
                .background(Theme.bgTertiary)
            }
            NoteEditorView(controller: controller)
        }
        .task(id: controller.revision) {
            // Worked out a moment after the last change, so a long note stays quick to type in.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let html = NoteHTMLSerializer.serializeForSave(controller.session.document)
            readout = Readout(changed: controller.session.isChanged, html: html.count > 4000 ? String(html.prefix(4000)) + "…" : html)
        }
        .task {
            if ProcessInfo.processInfo.arguments.contains("-EditorCaretAtEnd") {
                try? await Task.sleep(for: .milliseconds(300))
                controller.placeCaretAtEnd()
            }
        }
    }
}

#Preview("Mixed") {
    NavigationStack { EditorFixtureScreen(name: "mixed") }
}
#endif
