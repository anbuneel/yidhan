import Foundation
import Testing
@testable import YidhanCore

@Suite struct NoteHTMLSurveyTests {
    private static let marker = "QUOKKA-MARKER-5821"

    private static let notes = [
        "<p>\(marker) editable</p>",
        "<h1>\(marker)</h1>",
        "<p style=\"text-align: center;\">\(marker)</p>",
        "<p style=\"text-align: center;\">\(marker) again</p>",
        "<p><a href=\"https://example.com/\(marker)\">\(marker)</a></p>",
        "<p>\(marker)<br />b</p>",
        "<p>\(marker)  spaced</p>",
        "",
    ]

    @Test func countsByVerdictAndReason() {
        let result = NoteHTMLSurvey.run(Self.notes)
        #expect(result.total == 8)
        #expect(result.editable == 4)
        // The heading gains a paragraph; the double space becomes a no-break space; the
        // empty note becomes one empty paragraph.
        #expect(result.editableChangedBySave == 3)
        // The link has none of the web's `target` and `rel` (171-2).
        #expect(result.readOnly == [.textAlign: 2, .attribute: 1, .notStoredForm: 1])
        #expect(result.byteDiffFailures == 1)
        #expect(result.readOnlyTotal == 4)
    }

    @Test func theResultHoldsNoNoteText() throws {
        let result = NoteHTMLSurvey.run(Self.notes)
        let encoded = String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
        for rendering in [encoded, String(describing: result), String(reflecting: result), "\(Mirror(reflecting: result).children.map { "\($0.value)" })"] {
            #expect(!rendering.contains(Self.marker))
            #expect(!rendering.contains("QUOKKA"))
            #expect(!rendering.contains("example.com"))
        }
    }

    @Test func anEmptySurvey() {
        let result = NoteHTMLSurvey.run([String]())
        #expect(result == NoteHTMLSurveyResult())
        #expect(result.byteDiffFailures == 0)
    }
}
