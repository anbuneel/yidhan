import Foundation
import Testing
@testable import YidhanCore

// The shared search fixture, `tests/contract-fixtures/search-ranking.json`: made-up notes and queries
// with the order and highlighted terms the web's MiniSearch gives. The web checks the
// same file in `src/hooks/useNoteSearch.fixture.test.ts`.

struct SearchFixture: Decodable {
    struct Note: Decodable {
        let id: String
        let title: String
        let content: String
        let updatedAt: String
        let pinned: Bool
        let tags: [String]
        let decryptionFailed: Bool
    }

    struct Expected: Decodable {
        let id: String
        let terms: [String]
    }

    struct Query: Decodable {
        let query: String
        let expected: [Expected]
    }

    let notes: [Note]
    let queries: [Query]

    static let loaded: SearchFixture = {
        let url = Fixtures.directory.appendingPathComponent("search-ranking.json")
        do {
            return try JSONDecoder().decode(SearchFixture.self, from: Data(contentsOf: url))
        } catch {
            fatalError("search-ranking.json did not load: \(error)")
        }
    }()

    var libraryNotes: [LibraryNote] {
        notes.map { note in
            let date = ISO8601DateFormatter().date(from: note.updatedAt)!
            return LibraryNote(
                id: uuid(note.id),
                title: note.title,
                content: note.content,
                decryptionFailed: note.decryptionFailed,
                pinned: note.pinned,
                createdAt: date,
                updatedAt: date,
                tags: note.tags.map { LibraryTag(id: "tag-\($0)", name: $0) },
                preview: note.decryptionFailed ? nil : NotePreview.make(title: note.title, content: note.content)
            )
        }
    }
}

@MainActor
@Suite("Search: the shared fixture")
struct SearchFixtureTests {
    @Test func theFixtureCoversWhatItShould() {
        let fixture = SearchFixture.loaded
        #expect(fixture.queries.count >= 25)
        #expect(fixture.notes.contains { $0.decryptionFailed })
        #expect(fixture.queries.contains { $0.query.isEmpty })
        // One composed and one decomposed query.
        #expect(fixture.queries.contains { $0.query.unicodeScalars.contains("\u{00E9}") })
        #expect(fixture.queries.contains { $0.query.unicodeScalars.contains("\u{0301}") })
    }

    @Test(arguments: SearchFixture.loaded.queries.indices)
    func eachQueryGivesTheWebsOrderAndHighlights(position: Int) async {
        let fixture = SearchFixture.loaded
        let entry = fixture.queries[position]
        let notes = fixture.libraryNotes
        // Months only in the fixture, at noon UTC mid-month, so any time zone agrees.
        let outcome = await runSearch(notes, entry.query, calendar: .current)

        let shown: [LibraryNote]
        var highlights: [LowercaseUUID: [String]] = [:]
        switch outcome {
        case .all: shown = notes
        case .pending: Issue.record("did not settle"); return
        case .filtered(let notes): shown = notes
        case .ranked(let notes, let terms):
            shown = notes
            highlights = terms
        }

        #expect(shown.map(\.id.value) == entry.expected.map(\.id), "order for \(entry.query.debugDescription)")
        for (note, expected) in zip(shown, entry.expected) {
            let actual = jsSorted(highlights[note.id] ?? [])
            #expect(jsEqual(actual, expected.terms), "highlights for \(entry.query.debugDescription) on \(note.id): \(actual) vs \(expected.terms)")
        }
    }
}
