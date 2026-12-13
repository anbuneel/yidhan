#if DEBUG
import SwiftUI
import YidhanCore

/// A debug-only screen that renders each renderer fixture, so the renderer can be judged
/// before sign-in exists. Compiled out of release builds.
///
/// Open it by launching a Debug build with `-RendererGallery`, and add
/// `-RendererFixture <name>` to open one fixture directly:
///
///     xcrun simctl launch booted com.yidhan.app -RendererGallery -RendererFixture mixed
///
/// The fixtures are read from the source tree at
/// `ios/YidhanCore/Tests/YidhanCoreTests/NoteHTML/Fixtures`, which only the Simulator can
/// reach. They are not bundled into the app.
struct RendererGallery: View {
    static var isRequested: Bool {
        ProcessInfo.processInfo.arguments.contains("-RendererGallery")
    }

    @State private var path: [String] = RendererGallery.requestedFixture.map { [$0] } ?? []

    var body: some View {
        NavigationStack(path: $path) {
            List(RendererFixtures.names, id: \.self) { name in
                NavigationLink(name, value: name)
            }
            .navigationTitle("Renderer fixtures")
            .navigationDestination(for: String.self) { name in
                RendererFixtureScreen(name: name)
            }
        }
    }

    private static var requestedFixture: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-RendererFixture"), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }
}

struct RendererFixtureScreen: View {
    let name: String

    var body: some View {
        Group {
            switch RendererFixtures.document(named: name) {
            case .success(let document):
                NoteDocumentView(document: document)
            case .failure(let error):
                Text(verbatim: "Could not load \(name): \(error)")
                    .foregroundStyle(Theme.error)
                    .padding()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.cardBg)
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

enum RendererFixtures {
    /// A generated note of this many blocks, to check the top level builds lazily.
    static let longNoteName = "long-note-5000-blocks"

    static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // Debug
        .deletingLastPathComponent() // Yidhan
        .deletingLastPathComponent() // ios
        .appendingPathComponent("YidhanCore/Tests/YidhanCoreTests/NoteHTML/Fixtures")

    static var names: [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return files.filter { $0.hasSuffix(".html") }.map { String($0.dropLast(5)) }.sorted() + [longNoteName]
    }

    static func html(named name: String) throws -> String {
        if name == longNoteName {
            return (1...2500).map { "<h2>Section \($0)</h2><p>Paragraph \($0) of a very long note.</p>" }.joined()
        }
        return try String(contentsOf: directory.appendingPathComponent("\(name).html"), encoding: .utf8)
    }

    static func document(named name: String) -> Result<NoteDocument, Error> {
        Result { try NoteHTMLParser.parse(html(named: name)) }
    }
}

#Preview("Mixed, light") {
    NavigationStack { RendererFixtureScreen(name: "mixed") }
        .preferredColorScheme(.light)
}

#Preview("Mixed, dark") {
    NavigationStack { RendererFixtureScreen(name: "mixed") }
        .preferredColorScheme(.dark)
}

#Preview("Gallery") {
    RendererGallery()
}
#endif
