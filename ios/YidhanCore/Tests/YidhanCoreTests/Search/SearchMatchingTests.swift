import Foundation
import Testing
@testable import YidhanCore

// The web's "query semantics" cases from `useNoteSearch.test.ts`, then the text rules
// (tokens, case, composed and decomposed characters, plain text from HTML) and the
// highlight helpers from `searchText.ts`.

@MainActor
@Suite("Search: matching and ranking")
struct SearchMatchingTests {
    typealias N = SearchNotes

    // MARK: The web's query semantics

    @Test func ranksATitleMatchAboveTheSameMatchInContent() async {
        let notes = [
            N.note(1, title: "Field notes", content: "<p>Quiet harvest</p>"),
            N.note(2, title: "Quiet harvest", content: "<p>Field notes</p>"),
        ]
        #expect(await searchIds(notes, "harvest") == [N.id(2), N.id(1)])
    }

    @Test func findsALongerTermWithOneMissingCharacter() async {
        #expect(await searchIds([N.note(1, title: "Autumn harvest")], "harvst") == [N.id(1)])
    }

    @Test func reportsTheIndexedTokenThatSatisfiedAFuzzyMatch() async {
        let outcome = await runSearch([N.note(1, title: "Autumn harvest")], "harvst")
        guard case .ranked(_, let highlights) = outcome else { Issue.record("not ranked"); return }
        #expect(highlights[N.id(1)] == ["harvest"])
    }

    @Test func doesNotUsePrefixOrFuzzyMatchingForAOneCharacterQuery() async {
        let notes = [
            N.note(1, title: "Alpha"),
            N.note(2, content: "<p>Apricot</p>"),
            N.note(3, content: "<p>Beta</p>"),
        ]
        #expect(await searchIds(notes, "a").isEmpty)
    }

    @Test func requiresEveryFreeTextTermAcrossTitleAndContent() async {
        let notes = [
            N.note(1, title: "Quiet harvest", content: "<p>golden field</p>"),
            N.note(2, title: "Quiet room", content: "<p>stillness</p>"),
        ]
        #expect(await searchIds(notes, "quiet field") == [N.id(1)])
    }

    @Test func matchesAQuotedPhraseAsOneExactCaseInsensitiveTerm() async {
        let notes = [
            N.note(1, content: "<p>An Exact Phrase remains.</p>"),
            N.note(2, content: "<p>Exact words do not form the phrase.</p>"),
        ]
        #expect(await searchIds(notes, "\"exact phrase\"") == [N.id(1)])
    }

    @Test func appliesTagToTagFieldsCaseInsensitivelyNotLiteralNoteContent() async {
        let notes = [
            N.note(1, tags: ["Journal"]),
            N.note(2, content: "<p>This says tag:journal.</p>"),
        ]
        #expect(await searchIds(notes, "tag:journal") == [N.id(1)])
        #expect(await searchIds(notes, "tag:Journal") == [N.id(1)])
    }

    @Test func appliesIsPinnedToThePinnedField() async {
        let notes = [
            N.note(1, pinned: true),
            N.note(2, content: "<p>is:pinned</p>", pinned: false),
        ]
        #expect(await searchIds(notes, "is:pinned") == [N.id(1)])
    }

    @Test func makesBeforeInclusiveOfTheNamedUpdatedCalendarDay() async {
        let notes = [
            N.note(1, updatedAt: N.date(2026, 3, 14, 12)),
            N.note(2, updatedAt: N.date(2026, 3, 15, 23, 59)),
            N.note(3, updatedAt: N.date(2026, 3, 16, 0, 1)),
        ]
        #expect(await searchIds(notes, "before:2026-03-15") == [N.id(1), N.id(2)])
    }

    @Test func makesAfterInclusiveOfTheNamedUpdatedCalendarDay() async {
        let notes = [
            N.note(1, updatedAt: N.date(2026, 3, 14, 23, 59)),
            N.note(2, updatedAt: N.date(2026, 3, 15, 0, 1)),
            N.note(3, updatedAt: N.date(2026, 3, 16, 12)),
        ]
        #expect(await searchIds(notes, "after:2026-03-15") == [N.id(2), N.id(3)])
    }

    @Test func ignoresMalformedSupportedOperatorsWithoutHidingNotes() async {
        let notes = [
            N.note(1, content: "<p>Keep the literal tag: token.</p>"),
            N.note(2, content: "<p>Reminder: before:notadate</p>"),
        ]
        #expect(await searchIds(notes, "tag:") == notes.map(\.id))
        #expect(await searchIds(notes, "before:notadate") == notes.map(\.id))
    }

    @Test func treatsAnOperatorInsideAQuotedPhraseAsLiteralText() async {
        let notes = [
            N.note(1, content: "<p>Written as tag:journal.</p>"),
            N.note(2, tags: ["Journal"]),
        ]
        #expect(await searchIds(notes, "\"tag:journal\"") == [N.id(1)])
    }

    @Test func neverIndexesLockedNotesAndDropsOneThatLaterFailsToOpen() async {
        let locked = N.note(1, pinned: true, locked: true)
        let search = LibrarySearch(calendar: N.calendar)
        search.libraryDidLoad([locked])
        await search.waitUntilSettled()
        #expect(search.indexedIds.isEmpty)
        search.setQuery("anything")
        await search.waitUntilSettled()
        #expect(search.outcome.notes?.isEmpty == true)
        search.setQuery("is:pinned")
        #expect(search.outcome.notes == [locked])

        let unlocked = N.note(1, title: "Recovered thought", pinned: true)
        search.libraryDidLoad([unlocked])
        search.setQuery("recovered")
        await search.waitUntilSettled()
        #expect(search.outcome.notes == [unlocked])

        search.libraryDidLoad([locked])
        await search.waitUntilSettled()
        #expect(search.outcome.notes?.isEmpty == true)
    }

    @Test func combinesTagMonthBoundaryAndPhraseFiltersWithAnd() async {
        let notes = [
            N.note(1, content: "<p>The exact phrase is here.</p>", updatedAt: N.date(2026, 3, 31, 23, 59), tags: ["Journal"]),
            N.note(2, content: "<p>The exact phrase is here.</p>", updatedAt: N.date(2026, 4, 1, 0, 0), tags: ["Journal"]),
            N.note(3, content: "<p>The exact phrase is here.</p>", updatedAt: N.date(2026, 3, 20)),
        ]
        #expect(await searchIds(notes, "tag:journal before:2026-03 \"exact phrase\"") == [N.id(1)])
    }

    @Test func indexesANoteThatArrivesWhileTheQueryIsActive() async {
        let search = LibrarySearch(calendar: N.calendar)
        search.libraryDidLoad([])
        search.setQuery("newborn")
        await search.waitUntilSettled()
        #expect(search.outcome.notes?.isEmpty == true)
        let created = N.note(1, content: "<p>A newborn thought.</p>")
        search.libraryDidLoad([created])
        await search.waitUntilSettled()
        #expect(search.outcome.notes == [created])
    }

    // MARK: Ranking details

    @Test func aPrefixMatchesFromTwoUnitsAndAFuzzyMatchFromFour() async {
        let notes = [N.note(1, title: "Harvest")]
        #expect(await searchIds(notes, "h").isEmpty)
        #expect(await searchIds(notes, "ha") == [N.id(1)])
        #expect(await searchIds(notes, "hxr").isEmpty, "three units: no fuzzy")
        #expect(await searchIds(notes, "hxrv").isEmpty, "four units: one edit, but a fuzzy match is a whole word")
        #expect(await searchIds(notes, "hxrvest") == [N.id(1)], "seven units: one edit")
    }

    @Test func eightUnitsAllowTwoEditsAndSevenAllowOne() async {
        let notes = [N.note(1, title: "Gardening"), N.note(2, title: "Notebook")]
        #expect(await searchIds(notes, "gardxnxng") == [N.id(1)], "nine units, two edits")
        #expect(await searchIds(notes, "notxbxok") == [N.id(2)], "eight units, two edits")
        #expect(await searchIds(notes, "nxtxboo").isEmpty, "seven units, two edits")
    }

    @Test func transposedLettersCostTwoEdits() async {
        // Levenshtein, not Damerau: "gaendr" is two edits from "garden".
        let notes = [N.note(1, title: "Garden")]
        #expect(await searchIds(notes, "gaednr").isEmpty)
        #expect(await searchIds(notes, "gardn") == [N.id(1)])
    }

    @Test func aQuotedSingleWordHasNoPrefixOrFuzzy() async {
        let notes = [N.note(1, title: "Harvesting"), N.note(2, title: "Harvest")]
        #expect(await searchIds(notes, "\"harvest\"") == [N.id(2)], "the index needs the whole word")
        #expect(await searchIds(notes, "\"harv\"").isEmpty)
    }

    @Test func titleTierBeatsAStrongerContentScore() async {
        let notes = [
            N.note(1, title: "Other", content: "<p>Soup soup soup soup soup.</p>"),
            N.note(2, title: "A long title that mentions soup once among many other words", content: "<p>Nothing</p>"),
        ]
        #expect(await searchIds(notes, "soup") == [N.id(2), N.id(1)])
    }

    @Test func equalScoresBreakByIdAscending() async {
        let notes = [N.note(3, title: "Same words"), N.note(1, title: "Same words"), N.note(2, title: "Same words")]
        #expect(await searchIds(notes, "same") == [N.id(1), N.id(2), N.id(3)])
    }

    @Test func bm25MatchesMiniSearchForOneKnownCase() {
        // `calcBM25Score` with the default parameters, run in node.
        let one = NoteSearchIndex.bm25(frequency: 1, matching: 1, total: 2, fieldLength: 2, averageLength: 2)
        let two = NoteSearchIndex.bm25(frequency: 3, matching: 2, total: 7, fieldLength: 9, averageLength: 5.285714285714286)
        #expect(abs(one - 1.0397207708399179) < 1e-15)
        #expect(abs(two - 2.184156243057587) < 1e-15)
    }

    // MARK: Composed, decomposed, case and diacritics

    @Test func composedAndDecomposedWordsAreDifferentWordsAsOnTheWeb() async {
        let composed = N.note(1, title: "Caf\u{00E9}")
        let decomposed = N.note(2, title: "Cafe\u{0301}")
        let notes = [composed, decomposed]
        #expect(await searchIds(notes, "caf\u{00E9}") == [N.id(1)])
        #expect(await searchIds(notes, "cafe\u{0301}") == [N.id(2)])
        // "cafe" is a prefix of the decomposed word only.
        #expect(await searchIds(notes, "cafe") == [N.id(2), N.id(1)], "the composed one by one edit")
        #expect(await searchIds(notes, "\"caf\u{00E9}\"") == [N.id(1)])
    }

    @Test func caseFoldsAndDiacriticsDoNot() async {
        let notes = [N.note(1, title: "\u{00C9}T\u{00C9}"), N.note(2, title: "Ete")]
        #expect(await searchIds(notes, "\u{00E9}t\u{00E9}") == [N.id(1)])
        #expect(await searchIds(notes, "ETE") == [N.id(2)])
        #expect(await searchIds(notes, "ete") == [N.id(2)])
    }

    @Test func symbolsAreNotSeparators() async {
        // `<` and `>` are math symbols, not punctuation, so "<today>" is one token, as on
        // the web; "&" is punctuation.
        let notes = [N.note(1, content: "<p>On the &amp; agenda &lt;today&gt;.</p>")]
        #expect(await searchIds(notes, "today").isEmpty)
        #expect(await searchIds(notes, "<today>") == [N.id(1)])
        #expect(await searchIds(notes, "agenda") == [N.id(1)])
    }

    // MARK: Tokens

    @Test func rawTokensKeepJavaScriptsEmptyEnds() {
        #expect(SearchText.rawTokens("") == [""])
        #expect(SearchText.rawTokens(",") == ["", ""])
        #expect(SearchText.rawTokens("Hello, world.") == ["Hello", "world", ""])
        #expect(SearchText.rawTokens("a,,b") == ["a", "b"])
        #expect(SearchText.rawTokens("tab\tstays") == ["tab\tstays"])
        #expect(SearchText.rawTokens("line\nbreak\u{2029}para\u{00A0}nbsp") == ["line", "break", "para", "nbsp"])
        #expect(SearchText.rawTokens("gardener's") == ["gardener", "s"])
        #expect(SearchText.rawTokens("a+b=c $5") == ["a+b=c", "$5"])
    }

    @Test func editDistanceIsBoundedLevenshtein() {
        let units = { (s: String) in Array(s.utf16) }
        #expect(NoteSearchIndex.editDistance(units("kate"), units("cat"), limit: 2) == 2)
        #expect(NoteSearchIndex.editDistance(units("garden"), units("gaedrn"), limit: 2) == 2)
        #expect(NoteSearchIndex.editDistance(units("garden"), units("gaedrn"), limit: 1) == nil)
        #expect(NoteSearchIndex.editDistance(units("abc"), units("abc"), limit: 1) == 0)
        #expect(NoteSearchIndex.editDistance(units("abc"), units("abcdef"), limit: 2) == nil)
    }

    // MARK: Plain text

    @Test func plainTextDropsTagsDecodesEntitiesAndKeepsBlocksApart() {
        #expect(SearchText.plainText(fromHTML: "<p>Hello <strong>bold</strong> world.</p>") == "Hello bold world.")
        #expect(SearchText.plainText(fromHTML: "<p>apple</p><p>pear</p>") == "apple\npear")
        #expect(SearchText.plainText(fromHTML: "<p>a&amp;b &lt;c&gt; &quot;d&quot; &#39;e&#x27; f&nbsp;g</p>") == "a&b <c> \"d\" 'e' f\u{00A0}g")
        #expect(SearchText.plainText(fromHTML: "<p>&unknown; &amp</p>") == "&unknown; &amp")
        #expect(SearchText.plainText(fromHTML: "<p>one<br>two</p>") == "one\ntwo")
        #expect(SearchText.plainText(fromHTML: "<ul><li><p>first</p></li><li><p>second</p></li></ul>") == "first\nsecond")
        #expect(SearchText.plainText(fromHTML: "<p>keep</p><script>drop()</script><style>p{}</style><p>this</p>") == "keep\nthis")
        #expect(SearchText.plainText(fromHTML: #"<p><a href="x>y" title='a>b'>link</a> text</p>"#) == "link text")
        #expect(SearchText.plainText(fromHTML: "<p>a <!-- note --> b</p>") == "a  b")
        #expect(SearchText.plainText(fromHTML: "<p>1 < 2 and 3 > 2</p>") == "1 < 2 and 3 > 2")
        #expect(SearchText.plainText(fromHTML: "") == "")
    }

    @Test func aWordInASecondBlockIsFound() async {
        // The web runs blocks together ("applepear") and would miss "pear"; see
        // `SearchText.plainText(fromHTML:)`.
        let notes = [N.note(1, title: "Fruit", content: "<p>apple</p><p>pear</p>")]
        #expect(await searchIds(notes, "pear") == [N.id(1)])
    }

    // MARK: Highlights

    @Test func highlightMarksEveryMatchCaseInsensitively() {
        let runs = SearchText.highlight("Harvest the harvest", terms: ["harvest"])
        #expect(runs == [
            SearchTextRun(text: "Harvest", isMatch: true),
            SearchTextRun(text: " the ", isMatch: false),
            SearchTextRun(text: "harvest", isMatch: true),
        ])
    }

    @Test func overlappingMatchesMerge() {
        let runs = SearchText.highlight("gardening", terms: ["garden", "dening"])
        #expect(runs == [SearchTextRun(text: "gardening", isMatch: true)])
    }

    @Test func noTermsOrNoMatchIsPlainText() {
        #expect(SearchText.highlight("Plain", terms: []) == [SearchTextRun(text: "Plain", isMatch: false)])
        #expect(SearchText.snippet("Plain", terms: ["zzz"]) == nil)
    }

    @Test func snippetShowsContextAroundEachMatch() throws {
        let text = String(repeating: "x", count: 40) + " harvest " + String(repeating: "y", count: 40)
        let runs = try #require(SearchText.snippet(text, terms: ["harvest"]))
        let joined = runs.map(\.text).joined()
        #expect(joined.hasPrefix("…"))
        #expect(joined.hasSuffix("…"))
        #expect(runs.filter(\.isMatch).map(\.text) == ["harvest"])
        #expect(joined.utf16.count == 1 + 24 + 7 + 24 + 1)
    }

    @Test func aSnippetNeverSplitsAnEmoji() throws {
        // The window starts 24 units before the match, which lands on the second half
        // of an emoji here.
        let text = "a" + String(repeating: "🌱", count: 20) + " harvest"
        let runs = try #require(SearchText.snippet(text, terms: ["harvest"]))
        let joined = runs.map(\.text).joined()
        #expect(!joined.unicodeScalars.contains("\u{FFFD}"))
    }

    @Test func aTextWhoseLowercaseChangesLengthIsNotHighlighted() {
        // "İ" lowercases to two code points, so offsets would drift.
        #expect(SearchText.matchRanges(in: "İstanbul harvest", terms: ["harvest"]).isEmpty)
    }
}
