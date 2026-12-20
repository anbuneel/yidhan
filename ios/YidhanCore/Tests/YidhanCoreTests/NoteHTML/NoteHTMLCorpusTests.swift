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
        /// `edit` cases (167-4): the steps, and what the web stored after them.
        let steps: [EditStep]?
        let storedAfterEdit: String?
        let caretAfterEdit: [Int]?
        /// Where iOS differs from the web on purpose.
        let ios: IOSDifference?

        var testDescription: String { name }
    }

    struct IOSDifference: Decodable {
        let stored: String
        let caret: [Int]?
        let why: String
        /// `outsideSubset`: the web's result is outside v1. `trailingParagraph`: the
        /// web's TrailingNode paragraph existed before the edit; iOS adds it on save.
        let reason: String
    }

    /// One step of an edit. Places are [textblock index, offset in it].
    enum EditStep: Decodable {
        case at([Int])
        case select([Int], [Int])
        case key(String)
        case type(String)
        case command(String)
        case pasteHTML(String)
        case pasteText(String)
        case typeKeys(String)
        /// A tap on the box of the task item whose paragraph is this textblock (178-2).
        case check(Int)
        /// A mark button on the toolbar, by the mark's schema name (171-1).
        case mark(String)

        private enum Keys: String, CodingKey { case at, select, key, type, command, pasteHTML, pasteText, typeKeys, check, mark }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            if let point = try container.decodeIfPresent([Int].self, forKey: .at) {
                self = .at(point)
            } else if let points = try container.decodeIfPresent([[Int]].self, forKey: .select) {
                self = .select(points[0], points[1])
            } else if let key = try container.decodeIfPresent(String.self, forKey: .key) {
                self = .key(key)
            } else if let text = try container.decodeIfPresent(String.self, forKey: .type) {
                self = .type(text)
            } else if let html = try container.decodeIfPresent(String.self, forKey: .pasteHTML) {
                self = .pasteHTML(html)
            } else if let text = try container.decodeIfPresent(String.self, forKey: .pasteText) {
                self = .pasteText(text)
            } else if let text = try container.decodeIfPresent(String.self, forKey: .typeKeys) {
                self = .typeKeys(text)
            } else if let block = try container.decodeIfPresent(Int.self, forKey: .check) {
                self = .check(block)
            } else if let mark = try container.decodeIfPresent(String.self, forKey: .mark) {
                self = .mark(mark)
            } else {
                self = .command(try container.decode(String.self, forKey: .command))
            }
        }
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
