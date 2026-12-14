import Foundation
import Testing
@testable import YidhanCore

// The grammar of `src/utils/searchQuery.ts`. The first five tests are the web's own
// (`searchQuery.test.ts`), case for case. None of the web's cases is left out.

@Suite("Search: query grammar")
struct SearchQueryTests {
    private func term(_ value: String, quoted: Bool = false) -> SearchTextTerm {
        SearchTextTerm(value: value, normalized: value.lowercased(), quoted: quoted)
    }

    // MARK: The web's cases

    @Test func separatesEverySupportedOperatorFromTheFreeTextRemainder() {
        let parsed = ParsedSearchQuery.parse(#"tag:Journal is:pinned before:2026-03 after:2026-03-01 quiet "exact phrase""#)
        #expect(parsed.filters == SearchQueryFilters(
            tags: ["journal"],
            pinned: true,
            before: [SearchDateFilter(value: "2026-03", precision: .month)],
            after: [SearchDateFilter(value: "2026-03-01", precision: .day)]
        ))
        #expect(parsed.textTerms == [term("quiet"), term("exact phrase", quoted: true)])
    }

    @Test func supportsAQuotedMultiWordTagValue() {
        #expect(ParsedSearchQuery.parse(#"tag:"Daily Journal""#).filters.tags == ["daily journal"])
    }

    @Test func ignoresMalformedSupportedOperatorsWithoutTurningThemIntoText() {
        let parsed = ParsedSearchQuery.parse("tag: before:notadate")
        #expect(parsed.filters.tags.isEmpty)
        #expect(parsed.filters.before.isEmpty)
        #expect(parsed.textTerms.isEmpty)
    }

    @Test func treatsAnOperatorInsideAQuotedPhraseAsLiteralText() {
        let parsed = ParsedSearchQuery.parse(#""tag:journal""#)
        #expect(parsed.filters.tags.isEmpty)
        #expect(parsed.textTerms == [term("tag:journal", quoted: true)])
    }

    @Test func ignoresImpossibleCalendarDates() {
        let parsed = ParsedSearchQuery.parse("before:2026-02-30 after:2026-13")
        #expect(parsed.filters.before.isEmpty)
        #expect(parsed.filters.after.isEmpty)
        #expect(parsed.textTerms.isEmpty)
    }

    // MARK: More edges, read from the web's code

    @Test func operatorNamesAreCaseInsensitiveAndUnknownOnesAreText() {
        let parsed = ParsedSearchQuery.parse("TAG:Work IS:PINNED note:fake 10:30")
        #expect(parsed.filters.tags == ["work"])
        #expect(parsed.filters.pinned == true)
        #expect(parsed.textTerms == [term("note:fake"), term("10:30")])
    }

    @Test func isAcceptsOnlyPinnedAndSwallowsAnythingElse() {
        let parsed = ParsedSearchQuery.parse("is:archived is:")
        #expect(parsed.filters.pinned == nil)
        #expect(parsed.textTerms.isEmpty)
    }

    @Test func aTagIsOneToTwentyUTF16Units() {
        let twenty = String(repeating: "a", count: 20)
        #expect(ParsedSearchQuery.parse("tag:\(twenty)").filters.tags == [twenty])
        #expect(ParsedSearchQuery.parse("tag:\(twenty)a").filters.tags.isEmpty)
        // An emoji is two units, so ten of them is the limit.
        #expect(ParsedSearchQuery.parse("tag:" + String(repeating: "🌱", count: 10)).filters.tags.count == 1)
        #expect(ParsedSearchQuery.parse("tag:" + String(repeating: "🌱", count: 11)).filters.tags.isEmpty)
    }

    @Test func aQuotedTagValueIsTrimmed() {
        #expect(ParsedSearchQuery.parse(#"tag:"  Journal  ""#).filters.tags == ["journal"])
        #expect(ParsedSearchQuery.parse(#"tag:"   ""#).filters.tags.isEmpty)
    }

    @Test func aQuoteInsideATokenTogglesQuotingWithoutStartingAPhrase() {
        let parsed = ParsedSearchQuery.parse(#"ab"c d"e f"#)
        #expect(parsed.textTerms == [term("abc de"), term("f")])
    }

    @Test func anUnclosedQuoteRunsToTheEnd() {
        let parsed = ParsedSearchQuery.parse(#""open phrase tag:x"#)
        #expect(parsed.textTerms == [term("open phrase tag:x", quoted: true)])
        #expect(parsed.filters.tags.isEmpty)
    }

    @Test func javaScriptWhitespaceSplitsTokens() {
        let parsed = ParsedSearchQuery.parse("one\u{00A0}two\u{3000}three\u{2028}four\tfive")
        #expect(parsed.textTerms.map(\.value) == ["one", "two", "three", "four", "five"])
    }

    @Test func dateFormsAndLimits() {
        #expect(ParsedSearchQuery.parseDate("2024-02-29")?.precision == .day)
        #expect(ParsedSearchQuery.parseDate("2023-02-29") == nil)
        #expect(ParsedSearchQuery.parseDate("2026-00") == nil)
        #expect(ParsedSearchQuery.parseDate("2026-1") == nil)
        #expect(ParsedSearchQuery.parseDate("2026-01-1") == nil)
        #expect(ParsedSearchQuery.parseDate("26-01") == nil)
        #expect(ParsedSearchQuery.parseDate("2026-01-01-01") == nil)
        #expect(ParsedSearchQuery.parseDate("２０２６-01") == nil, "full-width digits are not \\d")
        #expect(ParsedSearchQuery.parseDate("2026-04-31") == nil)
        // `Date.UTC` reads years 0 to 99 as 1900 to 1999: 0004 is 1904, a leap year,
        // and 0000 is 1900, which is not.
        #expect(ParsedSearchQuery.parseDate("0004-02-29") != nil)
        #expect(ParsedSearchQuery.parseDate("0000-02-29") == nil)
    }

    @Test func freeTextKeepsItsCaseAndNormalizesALowercaseCopy() {
        let parsed = ParsedSearchQuery.parse("Été CAFÉ")
        #expect(parsed.textTerms.map(\.value) == ["Été", "CAFÉ"])
        #expect(parsed.textTerms.map(\.normalized) == ["été", "café"])
    }

    // MARK: Filters

    @Test func filtersCompareTheLastEditInTheLocalCalendarInclusively() {
        let calendar = SearchNotes.calendar
        let late = SearchNotes.note(1, updatedAt: SearchNotes.date(2026, 3, 15, 23, 59))
        let early = SearchNotes.note(2, updatedAt: SearchNotes.date(2026, 3, 16, 0, 1))
        let before = ParsedSearchQuery.parse("before:2026-03-15").filters
        let after = ParsedSearchQuery.parse("after:2026-03-16").filters
        #expect(before.matches(late, calendar: calendar))
        #expect(!before.matches(early, calendar: calendar))
        #expect(!after.matches(late, calendar: calendar))
        #expect(after.matches(early, calendar: calendar))

        // The same instant is a day later in Tokyo.
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        #expect(!before.matches(late, calendar: tokyo))
    }

    @Test func tagFiltersNeedEveryTagAndIgnoreCase() {
        let note = SearchNotes.note(1, tags: ["Journal", "Work"])
        #expect(ParsedSearchQuery.parse("tag:JOURNAL tag:work").filters.matches(note, calendar: SearchNotes.calendar))
        #expect(!ParsedSearchQuery.parse("tag:journal tag:home").filters.matches(note, calendar: SearchNotes.calendar))
    }
}
