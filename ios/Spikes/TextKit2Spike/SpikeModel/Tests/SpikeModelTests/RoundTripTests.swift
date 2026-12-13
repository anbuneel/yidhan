import Foundation
import Testing
@testable import SpikeModel

@Suite struct RoundTripTests {
    @Test(arguments: Samples.editable + [Samples.long])
    func editableSamplesRoundTripByteForByte(sample: Sample) {
        guard case let .editable(doc) = RoundTrip.check(sample.html) else {
            Issue.record("\(sample.id): \(RoundTrip.check(sample.html))")
            return
        }
        let storage = AttributedBridge.attributedString(from: doc)
        let back = AttributedBridge.document(from: storage, emptyForm: AttributedBridge.emptyForm(of: doc))
        #expect(Array(StoredHTMLSerializer.serialize(back).utf8) == Array(sample.html.utf8), "\(sample.id)")
    }

    @Test(arguments: Samples.notEditable)
    func outsideTheSubsetIsRefused(sample: Sample) {
        guard case let .notEditable(reason) = RoundTrip.check(sample.html) else {
            Issue.record("\(sample.id) was accepted")
            return
        }
        #expect(!reason.isEmpty)
    }

    @Test func refusalReasonsNameTheProblem() {
        func reason(_ id: String) -> String {
            if case let .notEditable(r) = RoundTrip.check(Samples.named(id)!.html) { return r }
            return "accepted"
        }
        #expect(reason("nestedList") == "nested list")
        #expect(reason("twoParagraphItem") == "a list item holds more than one paragraph")
        #expect(reason("codeBlock") == "block <pre> is outside the v1 subset")
        #expect(reason("link") == "attribute on <a>")
        #expect(reason("highlight") == "inline <mark> is outside the v1 subset")
        #expect(reason("wrongMarkOrder") == "re-serializing changes the bytes")
        #expect(reason("endsInEmptyHeading") == "the text view cannot hold this form")
    }

    @Test func composedAndDecomposedStayDistinctBytes() {
        let composed = "<p>caf\u{00E9}</p>"
        let decomposed = "<p>cafe\u{0301}</p>"
        // Swift String equality says these are equal; the bytes are not.
        #expect(composed == decomposed)
        #expect(Array(composed.utf8) != Array(decomposed.utf8))
        for html in [composed, decomposed] {
            guard case let .editable(doc) = RoundTrip.check(html) else {
                Issue.record("refused \(html)")
                continue
            }
            #expect(Array(StoredHTMLSerializer.serialize(doc).utf8) == Array(html.utf8))
        }
    }

    @Test func hardBreakIsALineSeparatorInsideOneParagraph() throws {
        let doc = try StoredHTMLParser.parse("<ul><li><p>a<br>b</p></li></ul><p></p>")
        let storage = AttributedBridge.attributedString(from: doc)
        #expect(storage.string == "a\u{2028}b\n")
    }

    @Test func listsBecomeOneParagraphPerItem() throws {
        let doc = try StoredHTMLParser.parse("<ol><li><p>a</p></li><li><p></p></li><li><p>c</p></li></ol><p></p>")
        let storage = AttributedBridge.attributedString(from: doc)
        #expect(storage.string == "a\n\nc\n")
        #expect(storage.attribute(.spikeBlock, at: 1, effectiveRange: nil) as? String == "ol")
        #expect(storage.attribute(.spikeBlock, at: 2, effectiveRange: nil) as? String == "ol")
    }
}

extension Sample: CustomTestStringConvertible {
    public var testDescription: String { id }
}
