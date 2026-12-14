import Foundation
import Testing
@testable import YidhanCore

// 172-1: the tag name rule, the tag filter and the trash's 30 days. Every name, id and
// word here is made up.

@Suite("Tags and trash: rules")
struct TagAndTrashRuleTests {
    private let existing = [LibraryTag(id: "a", name: "Journal"), LibraryTag(id: "b", name: "Ünïcode")]

    // MARK: Where the rule refuses

    @Test(arguments: ["", " ", "\u{3000}\t", "\u{FEFF}"])
    func emptyOrOnlySpaceIsRefused(name: String) {
        #expect(TagNameRule.validate(name, existing: []) == .failure(.empty))
    }

    @Test func overTwentyCodeUnitsIsRefusedAsJavaScriptCountsThem() {
        #expect(TagNameRule.validate(String(repeating: "a", count: 21), existing: []) == .failure(.tooLong))
        // 11 emoji are 11 characters but 22 UTF-16 units: the web's `length` is 22.
        #expect(TagNameRule.validate(String(repeating: "🌿", count: 11), existing: []) == .failure(.tooLong))
        #expect(TagNameRule.validate(String(repeating: "🌿", count: 10), existing: []) == .success(String(repeating: "🌿", count: 10)))
        #expect(TagNameRule.validate("  " + String(repeating: "a", count: 20) + "  ", existing: []) == .success(String(repeating: "a", count: 20)))
    }

    @Test(arguments: ["journal", "JOURNAL", "  Journal  ", "üNÏCODE"])
    func aDuplicateIgnoringCaseIsRefused(name: String) {
        #expect(TagNameRule.validate(name, existing: existing) == .failure(.duplicate))
    }

    @Test func aDuplicateIsCodeUnitForCodeUnitAsTheWebCompares() {
        // "Ünïcode" decomposed is another string to `===`.
        let decomposed = "U\u{0308}ni\u{0308}code"
        #expect(TagNameRule.validate(decomposed, existing: existing) == .success(decomposed))
    }

    @Test func aTagMayKeepItsOwnNameInAnotherCase() {
        #expect(TagNameRule.validate("JOURNAL", existing: existing, excluding: "a") == .success("JOURNAL"))
        #expect(TagNameRule.validate("JOURNAL", existing: existing, excluding: "b") == .failure(.duplicate))
    }

    @Test func theWordsAreTheWebs() {
        #expect(TagNameProblem.empty.message == "Tag name is required")
        #expect(TagNameProblem.tooLong.message == "Tag name must be 20 characters or less")
        #expect(TagNameProblem.duplicate.message == "A tag with this name already exists")
        #expect(TagDefaults.color == "stone")
        #expect(TagColor.keys.contains(TagDefaults.color))
    }

    // MARK: The filter

    @Test func theFilterNeedsEverySelectedTag() {
        let both = SearchNotes.note(1, title: "Fake", tags: ["Journal", "Work"])
        let one = SearchNotes.note(2, title: "Fake", tags: ["Journal"])
        let none = SearchNotes.note(3, title: "Fake")
        #expect(TagFilter.apply([both, one, none], selected: []).count == 3)
        #expect(TagFilter.apply([both, one, none], selected: ["tag-Journal"]).map(\.id) == [both.id, one.id])
        #expect(TagFilter.apply([both, one, none], selected: ["tag-Journal", "tag-Work"]).map(\.id) == [both.id])
        #expect(TagFilter.apply([both, one, none], selected: ["tag-Gone"]).isEmpty)
    }

    @Test func theScopeLineNamesTheTagsAsTheWebDoes() {
        #expect(TagFilter.scope(["Journal"]) == "Journal")
        #expect(TagFilter.scope(["Journal", "Work"]) == "Journal and Work")
        #expect(TagFilter.scope(["Journal", "Work", "Home"]) == "Journal, Work and Home")
        #expect(TagCopy.nothingIn("Journal", matches: " sundial ") == "Nothing in Journal matches \u{201C}sundial\u{201D}.")
        #expect(TagCopy.line([LibraryTag(id: "a", name: "Journal"), LibraryTag(id: "b", name: "Work")]) == "Journal · Work")
    }

    // MARK: The trash's 30 days

    @Test func thirtyDaysIsShownAndAMomentMoreIsHidden() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let ms = Int64(1_800_000_000) * 1000
        let thirty = Int64(30) * 86_400_000
        #expect(!FadedNoteRetention.isExpired(deletedAtMilliseconds: ms - thirty, now: now))
        #expect(FadedNoteRetention.isExpired(deletedAtMilliseconds: ms - thirty - 1, now: now))
        #expect(!FadedNoteRetention.isExpired(deletedAtMilliseconds: ms, now: now))
    }

    @Test func theCountdownIsInCalendarDaysAndNeverBelowZero() {
        let calendar = SearchNotes.calendar
        // June: no daylight saving change inside the 30 days.
        let deletedAt = SearchNotes.date(2026, 6, 1, 23, 30)
        #expect(FadedNoteRetention.daysRemaining(deletedAt: deletedAt, now: SearchNotes.date(2026, 6, 1, 23, 45), calendar: calendar) == 30)
        #expect(FadedNoteRetention.daysRemaining(deletedAt: deletedAt, now: SearchNotes.date(2026, 6, 30, 1), calendar: calendar) == 1)
        #expect(FadedNoteRetention.daysRemaining(deletedAt: deletedAt, now: SearchNotes.date(2026, 7, 1, 9), calendar: calendar) == 0)
        #expect(FadedNoteRetention.daysRemaining(deletedAt: deletedAt, now: SearchNotes.date(2026, 8, 1), calendar: calendar) == 0)
        #expect(NoteActionCopy.countdown(daysRemaining: 0) == "Deleted today")
        #expect(NoteActionCopy.countdown(daysRemaining: 1) == "Deleted tomorrow")
        #expect(NoteActionCopy.countdown(daysRemaining: 12) == "Deleted in 12 days")
        #expect(NoteActionCopy.deleteAllMessage(count: 1) == "1 note will be deleted. This can't be undone.")
        #expect(NoteActionCopy.deleteAllMessage(count: 3) == "3 notes will be deleted. This can't be undone.")
    }
}

@MainActor
@Suite("Library: the tag filter")
struct LibraryTagFilterTests {
    private func loaded(_ notes: [LibraryNote]) -> Library {
        let library = Library()
        library.finishLoad(library.beginLoad(), with: .success(notes))
        return library
    }

    @Test func searchRunsOverTheFilteredNotesOnly() async {
        let tagged = SearchNotes.note(1, title: "Fake sundial", tags: ["Journal"])
        let untagged = SearchNotes.note(2, title: "Fake sundial too")
        let library = loaded([tagged, untagged])
        library.toggleTagFilter("tag-Journal")
        library.search.setQuery("sundial")
        await library.search.waitUntilSettled()
        #expect(library.search.outcome.notes?.map(\.id) == [tagged.id])
        // "Search all notes": the filter goes, the query stays.
        library.clearTagFilter()
        await library.search.waitUntilSettled()
        #expect(library.search.query == "sundial")
        #expect(Set(library.search.outcome.notes?.map(\.id) ?? []) == [tagged.id, untagged.id])
    }

    @Test func theFilterNeverNarrowsWhatExportReads() {
        let tagged = SearchNotes.note(1, title: "Fake", tags: ["Journal"])
        let untagged = SearchNotes.note(2, title: "Fake")
        let library = loaded([tagged, untagged])
        library.toggleTagFilter("tag-Journal")
        #expect(library.visibleNotes.map(\.id) == [tagged.id])
        #expect(library.notes.map(\.id) == [tagged.id, untagged.id])
    }

    @Test func aLockOrAFailedReadClearsTheFilter() {
        let library = loaded([SearchNotes.note(1, title: "Fake", tags: ["Journal"])])
        library.toggleTagFilter("tag-Journal")
        library.clear()
        #expect(library.selectedTagIds.isEmpty)
        let again = loaded([SearchNotes.note(1, title: "Fake", tags: ["Journal"])])
        again.toggleTagFilter("tag-Journal")
        again.finishLoad(again.beginLoad(), with: .failure(.unsafeData))
        #expect(again.selectedTagIds.isEmpty)
        #expect(again.visibleNotes.isEmpty)
    }

    @Test func aDeletedTagLeavesTheFilter() {
        let library = loaded([SearchNotes.note(1, title: "Fake", tags: ["Journal", "Work"])])
        library.toggleTagFilter("tag-Journal")
        library.toggleTagFilter("tag-Work")
        library.pruneTagFilter(to: ["tag-Work"])
        #expect(library.selectedTagIds == ["tag-Work"])
    }

    @Test func nothingFiltersBeforeTheLibraryLoads() {
        let library = Library()
        library.toggleTagFilter("tag-Journal")
        #expect(library.selectedTagIds.isEmpty)
    }

    @Test func theTagsOfTheLoadedNotesAreListedByName() {
        let library = loaded([
            SearchNotes.note(1, title: "Fake", tags: ["Work", "Journal"]),
            SearchNotes.note(2, title: "Fake", tags: ["Journal", "Home"]),
        ])
        #expect(library.tagsInNotes.map(\.name) == ["Home", "Journal", "Work"])
    }
}
