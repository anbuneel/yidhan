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
        #expect(sections.map(\.chapter) == [.pinned, .thisWeek, .lastWeek])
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
        ("2026-12-13", "thisWeek"), ("2026-12-06", "thisWeek"), ("2026-12-05", "lastWeek"),
        ("2026-11-29", "lastWeek"), ("2026-11-28", "thisMonth"), ("2026-11-13", "thisMonth"),
        ("2026-11-12", "earlier"), ("2026-09-14", "earlier"), ("2026-09-13", "archive"),
    ]

    @Test(arguments: chapterCases)
    func chapterBoundariesMatchTheWeb(day: String, chapter: String) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = LibraryTime.parse("2026-12-13T18:00:00+00:00")!
        let date = LibraryTime.parse("\(day)T23:59:00+00:00")!
        #expect(LibraryChapter.forDate(date, now: now, calendar: calendar).rawValue == chapter)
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
        #expect(preview == NotePreview(title: "Title", preview: "First Second"))
    }

    @Test func anUntitledNoteShowsItsFirstLineAndPreviewsFromTheSecond() {
        let preview = NotePreview.make(title: "", content: "<h2>Heading line</h2><p>Body <strong>text</strong></p>")
        #expect(preview == NotePreview(title: "Heading line", preview: "Body text"))
    }

    @Test func aHardBreakEndsTheFirstLine() {
        let preview = NotePreview.make(title: "", content: "<p>Line one<br>Line two</p>")
        #expect(preview == NotePreview(title: "Line one", preview: "Line two"))
    }

    @Test func anEmptyNoteIsUntitledWithNoContent() {
        #expect(NotePreview.make(title: "", content: "") == NotePreview(title: "Untitled", preview: "No content"))
        #expect(NotePreview.make(title: "", content: "<p></p>") == NotePreview(title: "Untitled", preview: "No content"))
        #expect(NotePreview.make(title: "T", content: "<p> </p>") == NotePreview(title: "T", preview: "No content"))
        #expect(NotePreview.make(title: "", content: "<p>Only line</p>") == NotePreview(title: "Only line", preview: ""))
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

    @Test func markupInTheBodyIsNeverPreviewText() {
        let preview = NotePreview.make(title: "T", content: #"<p>Safe &lt;b&gt; text</p><script>alert(1)</script>"#)
        #expect(preview.preview == "Safe <b> text")
    }
}
