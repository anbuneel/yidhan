import Foundation
import Testing
@testable import YidhanCore

/// `web-markdown-export.json`: what the web's `htmlToMarkdown` and `downloadMarkdownZip`
/// write, recorded by `scripts/markdown-export-fixture.mjs` (checked in iOS CI). The
/// Swift port must write the same text, byte for byte.
struct WebMarkdownFixture: Decodable {
    struct Conversion: Decodable, CustomTestStringConvertible {
        let name: String
        let html: String
        let markdown: String
        var testDescription: String { name }
    }

    struct FileNote: Decodable {
        let title: String
        let content: String
        let tags: [String]
        let pinned: Bool
        let decryptionFailed: Bool
    }

    struct File: Decodable, CustomTestStringConvertible {
        let name: String
        let notes: [FileNote]
        let fileName: String
        let fileText: String
        var testDescription: String { name }
    }

    let exportedAt: String
    let corpus: [Conversion]
    let edges: [Conversion]
    let files: [File]

    static let loaded: WebMarkdownFixture = {
        let url = Fixtures.directory.appendingPathComponent("web-markdown-export.json")
        do {
            return try JSONDecoder().decode(WebMarkdownFixture.self, from: Data(contentsOf: url))
        } catch {
            fatalError("web-markdown-export.json did not load: \(error)")
        }
    }()
}

@Suite("Markdown: the web's output, byte for byte") struct WebMarkdownTests {
    /// Every stored form in the note HTML corpus.
    @Test func everyCorpusFormMatchesTheWeb() throws {
        let fixture = WebMarkdownFixture.loaded
        #expect(fixture.corpus.count > 900)
        var mismatches: [String] = []
        for entry in fixture.corpus where try WebMarkdown.htmlToMarkdown(entry.html) != entry.markdown {
            mismatches.append(entry.name)
        }
        #expect(mismatches.isEmpty, "\(mismatches.count) differ, first: \(mismatches.prefix(5))")
    }

    @Test(arguments: WebMarkdownFixture.loaded.edges)
    func edgeCaseMatchesTheWeb(_ entry: WebMarkdownFixture.Conversion) throws {
        let swift = try WebMarkdown.htmlToMarkdown(entry.html)
        #expect(Array(swift.utf16) == Array(entry.markdown.utf16), "\(entry.name): \(swift.debugDescription) vs \(entry.markdown.debugDescription)")
    }

    /// The whole file `downloadMarkdownZip` saves, for the same notes, and its name.
    @Test(arguments: WebMarkdownFixture.loaded.files)
    func wholeExportMatchesTheWeb(_ entry: WebMarkdownFixture.File) throws {
        let fixture = WebMarkdownFixture.loaded
        let exportedAt = try #require(ServerTimestamp.milliseconds(fixture.exportedAt)).date
        let notes = entry.notes.enumerated().map { index, note in
            note.decryptionFailed
                ? ExportKit.locked(index + 1)
                : ExportKit.note(index + 1, title: note.title, content: note.content, pinned: note.pinned,
                                 tags: note.tags.enumerated().map { ExportKit.tag("t-\(index)-\($0.offset)", $0.element) })
        }
        let export = try MarkdownExporter.export(notes, exportedAt: exportedAt, timeZone: ExportKit.utc, isCancelled: { false })
        let locked = entry.notes.filter(\.decryptionFailed).count
        #expect(export.lockedCount == locked)
        if notes.count == locked {
            // The web saves an empty file; the phone says there is nothing to export.
            #expect(export.isEmpty)
            #expect(entry.fileText.isEmpty)
            return
        }
        let file = try #require(export.files.first)
        #expect(export.files.count == 1)
        #expect(file.name == entry.fileName)
        #expect(file.data == Data(entry.fileText.utf8), "\(entry.name): \(String(decoding: file.data, as: UTF8.self).debugDescription)")
    }
}

private extension Int64 {
    var date: Date { Date(timeIntervalSince1970: TimeInterval(self) / 1000) }
}
