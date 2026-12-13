import Foundation
import Testing
@testable import YidhanCore

/// `web-note-html.json`: stored-form HTML written by the web code
/// (`scripts/note-html-corpus.mjs`). Every case is synthetic.
struct WebNoteCorpus: Decodable {
    struct Case: Decodable, CustomTestStringConvertible {
        let name: String
        let source: String
        let expect: String
        let input: String
        let stored: String
        let storedAfterFirstTransaction: String?
        let storedUtf8Hex: String

        var testDescription: String { name }
    }

    let schemaMarkOrder: [String]
    let cases: [Case]

    static let url = Fixtures.directory.appendingPathComponent("web-note-html.json")

    static let loaded: WebNoteCorpus = {
        do {
            return try JSONDecoder().decode(WebNoteCorpus.self, from: Data(contentsOf: url))
        } catch {
            fatalError("web-note-html.json did not load: \(error)")
        }
    }()
}

@Suite struct NoteHTMLCorpusTests {
    static let cases = WebNoteCorpus.loaded.cases

    @Test func theCorpusLoaded() {
        #expect(Self.cases.count > 200)
    }

    @Test(arguments: cases)
    func everyCaseGetsItsVerdictAndRoundTripsByteForByte(entry: WebNoteCorpus.Case) throws {
        // The decoder must not have changed a byte, or nothing below means anything.
        #expect(Data(entry.stored.utf8).hex == entry.storedUtf8Hex)

        switch FidelityGate.check(entry.stored) {
        case .editable(let document):
            #expect(entry.expect == "editable", "opened editable, expected \(entry.expect)")
            #expect(Data(NoteHTMLSerializer.serialize(document).utf8).hex == entry.storedUtf8Hex)
        case .readOnly(let reason):
            #expect(entry.expect == reason.rawValue, "read-only for \(reason.rawValue)")
        }
    }

    /// What the web autosaves after its first transaction is what iOS saves for the same
    /// unedited note: the TrailingNode rule, checked against the web itself.
    @Test(arguments: cases.filter { $0.source == "editor" && $0.expect == "editable" })
    func saveMatchesTheWebsFirstTransaction(entry: WebNoteCorpus.Case) throws {
        let afterTransaction = try #require(entry.storedAfterFirstTransaction)
        guard case .editable(let document) = FidelityGate.check(entry.stored) else {
            Issue.record("not editable")
            return
        }
        #expect(Array(NoteHTMLSerializer.serializeForSave(document).utf8) == Array(afterTransaction.utf8))
    }

    @Test func everyReasonIsPinnedByACase() {
        let expected = Set(Self.cases.map(\.expect))
        for reason in ReadOnlyReason.allCases where reason != .unparseable {
            #expect(expected.contains(reason.rawValue), "no corpus case for \(reason.rawValue)")
        }
        let known = Set(ReadOnlyReason.allCases.map(\.rawValue) + ["editable"])
        #expect(expected.isSubset(of: known))
    }

    @Test func theWebsMarkOrderPutsBoldOutsideItalic() {
        let order = WebNoteCorpus.loaded.schemaMarkOrder
        #expect(order == ["link", "bold", "code", "italic", "strike", "underline", "highlight"])
    }

    @Test func caseNamesAreUnique() {
        let names = Self.cases.map(\.name)
        #expect(Set(names).count == names.count)
    }
}
