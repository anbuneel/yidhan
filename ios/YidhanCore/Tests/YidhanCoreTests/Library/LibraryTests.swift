import Foundation
import Testing
@testable import YidhanCore

@Suite("Library: rows, order, chapters, previews and dates")
struct LibraryTests {
    static let account = Fixtures.web.vault.account("migrated")
    var keys: MasterKey { Self.account.masterKey }
    var userId: LowercaseUUID { uuid(Self.account.userId) }

    @Test func notesComeNewestEditFirstWithTagsAsPlainLabels() throws {
        let rows = PulledRows(
            notes: [
                LibraryRows.encrypted(id: LibraryRows.ids[0], title: "Older", content: "<p>a</p>", keys: keys, userId: userId, updatedAt: "2026-12-01T10:00:00+00:00"),
                LibraryRows.encrypted(id: LibraryRows.ids[1], title: "Newer", content: "<p>b</p>", keys: keys, userId: userId, updatedAt: "2026-12-12T10:00:00.5+00:00"),
                LibraryRows.encrypted(id: LibraryRows.ids[2], title: "Pinned", content: "<p>c</p>", keys: keys, userId: userId, pinned: true, updatedAt: "2026-11-01T10:00:00+00:00"),
            ],
            tags: [
                ServerTagRow(id: "t1", name: "Work", color: "stone"),
                ServerTagRow(id: "t2", name: "journal", color: "sage"),
                ServerTagRow(id: "t3", name: "Unlinked", color: "sage"),
            ],
            noteTags: [
                ServerNoteTagRow(noteId: LibraryRows.ids[1], tagId: "t1"),
                ServerNoteTagRow(noteId: LibraryRows.ids[1].uppercased(), tagId: "t2"),
                ServerNoteTagRow(noteId: LibraryRows.ids[1], tagId: "missing"),
            ]
        )
        let notes = try LibraryBuilder.build(rows, keys: keys, userId: userId)
        #expect(notes.map(\.title) == ["Newer", "Older", "Pinned"])
        #expect(notes[0].tags.map(\.name) == ["journal", "Work"])
        #expect(notes[1].tags.isEmpty)

        let now = LibraryTime.parse("2026-12-13T12:00:00+00:00")!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let sections = LibrarySection.group(notes, now: now, calendar: calendar)
        #expect(sections.map(\.chapter) == [.pinned, .thisWeek, .month(year: 2026, month: 12)])
        #expect(sections.map { $0.notes.map(\.title) } == [["Pinned"], ["Newer"], ["Older"]])
    }

    @Test func displayUpdatedAtWinsOverUpdatedAt() throws {
        var row = LibraryRows.encrypted(id: LibraryRows.ids[0], title: "A", content: "<p>a</p>", keys: keys, userId: userId, updatedAt: "2026-12-13T10:00:00+00:00")
        row.displayUpdatedAt = "2026-01-02T03:04:05+00:00"
        let note = try #require(try LibraryBuilder.build(PulledRows(notes: [row]), keys: keys, userId: userId).first)
        #expect(note.updatedAt == LibraryTime.parse("2026-01-02T03:04:05+00:00"))
    }

    @Test func aTitleIsShownAsStoredPlainText() throws {
        let title = "a < b & c <script>x</script> &amp;"
        let row = LibraryRows.encrypted(id: LibraryRows.ids[0], title: title, content: "<p>Body</p>", keys: keys, userId: userId)
        let note = try #require(try LibraryBuilder.build(PulledRows(notes: [row]), keys: keys, userId: userId).first)
        #expect(note.title == title)
        #expect(note.preview?.title == title)
    }

    static let chapterCases: [(String, String)] = [
        ("2026-12-14", "thisWeek"), ("2026-12-13", "thisWeek"), ("2026-12-06", "thisWeek"),
        ("2026-12-05", "2026-12"), ("2026-12-01", "2026-12"), ("2026-11-30", "2026-11"),
        ("2026-01-01", "2026-01"), ("2025-12-31", "2025"), ("2025-01-01", "2025"), ("2019-06-10", "2019"),
    ]

    @Test(arguments: chapterCases)
    func chapterBoundariesMatchTheWeb(day: String, chapter: String) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = LibraryTime.parse("2026-12-13T18:00:00+00:00")!
        let date = LibraryTime.parse("\(day)T23:59:00+00:00")!
        #expect(LibraryChapter.forDate(date, now: now, calendar: calendar).key == chapter)
    }

    /// In the first week of January, late December is still This week; before that it is
    /// last year, never a month.
    @Test func thisWeekWinsOverTheYear() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = LibraryTime.parse("2027-01-03T12:00:00+00:00")!
        let within = LibraryTime.parse("2026-12-27T12:00:00+00:00")!
        let before = LibraryTime.parse("2026-12-26T12:00:00+00:00")!
        #expect(LibraryChapter.forDate(within, now: now, calendar: calendar) == .thisWeek)
        #expect(LibraryChapter.forDate(before, now: now, calendar: calendar) == .year(2026))
    }

    /// A phone set to the Buddhist calendar is in 2569. The chapters stay the web's.
    @Test func anotherCalendarChangesNoYear() {
        var calendar = Calendar(identifier: .buddhist)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = LibraryTime.parse("2026-12-13T18:00:00+00:00")!
        #expect(LibraryChapter.forDate(LibraryTime.parse("2025-03-01T00:00:00+00:00")!, now: now, calendar: calendar).label == "2025")
        #expect(LibraryChapter.forDate(LibraryTime.parse("2026-03-01T00:00:00+00:00")!, now: now, calendar: calendar).label == "March")
    }

    @Test func monthsAndYearsStartFoldedInALargerLibrary() {
        let march = LibraryChapter.month(year: 2026, month: 3)
        #expect(LibrarySection.startsOpen(.pinned, first: .pinned, noteCount: 500))
        #expect(LibrarySection.startsOpen(.thisWeek, first: .pinned, noteCount: 500))
        #expect(LibrarySection.startsOpen(march, first: .pinned, noteCount: 19))
        #expect(!LibrarySection.startsOpen(march, first: .pinned, noteCount: 20))
        #expect(LibrarySection.startsOpen(march, first: march, noteCount: 20))
        #expect(!LibrarySection.startsOpen(.year(2025), first: march, noteCount: 20))
    }

    static let relativeCases: [(Double, String)] = [
        (0, "Just now"), (59, "Just now"), (60, "1 minute ago"), (125, "2 minutes ago"),
        (3600, "1 hour ago"), (7200, "2 hours ago"), (86_400, "Yesterday"), (3 * 86_400, "3 days ago"),
        (7 * 86_400, "1 week ago"), (21 * 86_400, "3 weeks ago"), (30 * 86_400, "1 month ago"),
        (29 * 86_400, "4 weeks ago"), (28 * 86_400, "4 weeks ago"), (200 * 86_400, "6 months ago"),
    ]

    @Test(arguments: relativeCases)
    func relativeTimesMatchTheWeb(secondsAgo: Double, text: String) {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(LibraryTime.relative(now.addingTimeInterval(-secondsAgo), now: now) == text)
    }

    @Test func pastAYearTheDateIsShown() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let text = LibraryTime.relative(now.addingTimeInterval(-400 * 86_400), now: now, locale: Locale(identifier: "en_US"))
        #expect(text.contains("/"))
    }

    @Test func timestampsParseWithAndWithoutFractions() {
        #expect(LibraryTime.parse("2026-12-13T10:20:30.123456+00:00") != nil)
        #expect(LibraryTime.parse("2026-12-13T10:20:30+00:00") != nil)
        #expect(LibraryTime.parse("2026-12-13T10:20:30Z") != nil)
        #expect(LibraryTime.parse("yesterday") == nil)
        #expect(LibraryTime.parse(nil) == nil)
    }

    // MARK: Previews

    @Test func aTitledNoteShowsItsTitleAndBody() {
        let preview = NotePreview.make(title: "Title", content: "<p>First</p><p>Second</p>")
        #expect(shown(preview) == ["Title", "First Second"])
    }

    @Test func anUntitledNoteShowsItsFirstLineAndPreviewsFromTheSecond() {
        let preview = NotePreview.make(title: "", content: "<h2>Heading line</h2><p>Body <strong>text</strong></p>")
        #expect(shown(preview) == ["Heading line", "Body text"])
    }

    @Test func aHardBreakEndsTheFirstLine() {
        let preview = NotePreview.make(title: "", content: "<p>Line one<br>Line two</p>")
        #expect(shown(preview) == ["Line one", "Line two"])
    }

    @Test func anEmptyNoteIsUntitledWithNoContent() {
        #expect(shown(NotePreview.make(title: "", content: "")) == ["Untitled", "No content"])
        #expect(shown(NotePreview.make(title: "", content: "<p></p>")) == ["Untitled", "No content"])
        #expect(shown(NotePreview.make(title: "T", content: "<p> </p>")) == ["T", "No content"])
        #expect(shown(NotePreview.make(title: "", content: "<p>Only line</p>")) == ["Only line", ""])
    }

    @Test func aLongFirstLineIsCutAtAWordEnd() {
        let words = Array(repeating: "word", count: 30).joined(separator: " ")
        let preview = NotePreview.make(title: "", content: "<p>\(words)</p>")
        #expect(preview.title.hasSuffix("word…"))
        #expect(preview.title.utf16.count <= NotePreview.firstLineMaxCharacters + 1)
    }

    @Test func aLongPreviewEndsInAnEllipsis() {
        let body = Array(repeating: "words", count: 60).joined(separator: " ")
        let preview = NotePreview.make(title: "T", content: "<p>\(body)</p>")
        #expect(preview.preview.hasSuffix("..."))
        #expect(!preview.preview.hasSuffix(" ..."))
        #expect(preview.preview.count <= NotePreview.previewMaxCharacters + 3)
    }

    @Test func listsTasksQuotesAndCodeGiveTheirText() {
        let html = #"<ul data-type="taskList"><li data-checked="true"><label><input type="checkbox" checked></label><div><p>Task</p></div></li></ul><blockquote><p>Quote</p></blockquote>"# + "<pre><code>a\nb</code></pre>" + #"<hr><ol><li><p>Item</p></li></ol>"#
        let preview = NotePreview.make(title: "", content: html)
        #expect(preview.title == "Task")
        #expect(preview.preview == "Quote a b Item")
    }

    @Test func aCardKeepsOneBlockPerLineAndMarksListItems() {
        let html = "<p>Vision</p><ul><li><p>Beautiful UI</p></li><li><p>World-leading UX</p></li></ul>"
            + "<ol><li><p>First</p></li></ol>" + "<pre><code>a\nb</code></pre>"
            + #"<ul data-type="taskList"><li data-checked="false"><label><input type="checkbox"></label><div><p>Task</p></div></li></ul>"#
        let preview = NotePreview.make(title: "To do", content: html)
        #expect(preview.card == "Vision\n• Beautiful UI\n• World-leading UX\n1. First\na\nb\n• Task")
        // The one-line preview, for list rows and search, is unchanged: no marks.
        #expect(preview.preview == "Vision Beautiful UI World-leading UX First a b Task")
    }

    @Test func anUntitledNoteStartingWithAListHasNoMarkInItsTitle() {
        let preview = NotePreview.make(title: "", content: "<ul><li><p>First</p></li><li><p>Second</p></li></ul>")
        #expect(preview.title == "First")
        #expect(preview.card == "• Second")
    }

    @Test func aCardStopsAtItsLineAndCharacterCaps() {
        let many = (1...20).map { "<p>Line \($0)</p>" }.joined()
        #expect(NotePreview.make(title: "T", content: many).card.split(separator: "\n").count == 8)
        let long = "<p>" + Array(repeating: "words", count: 120).joined(separator: " ") + "</p>"
        let card = NotePreview.make(title: "T", content: long).card
        #expect(card.hasSuffix("...") && !card.hasSuffix(" ..."))
        #expect(card.count <= NotePreview.cardMaxCharacters + 3)
    }

    @Test func anEmptyCardFallsBackLikeThePreview() {
        #expect(NotePreview.make(title: "T", content: "").card == "No content")
        #expect(NotePreview.make(title: "", content: "<p>Only line</p>").card == "")
        #expect(NotePreview(title: "T", preview: "p").card == "p")
    }

    @Test func markupInTheBodyIsNeverPreviewText() {
        let preview = NotePreview.make(title: "T", content: #"<p>Safe &lt;b&gt; text</p><script>alert(1)</script>"#)
        #expect(preview.preview == "Safe <b> text")
    }

    private func shown(_ preview: NotePreview) -> [String] { [preview.title, preview.preview] }
}
