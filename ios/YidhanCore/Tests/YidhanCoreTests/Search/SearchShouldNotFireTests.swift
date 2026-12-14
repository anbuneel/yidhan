import Foundation
import Testing
@testable import YidhanCore

// 172-2: library search. The cases where something should NOT happen come first.

@MainActor
@Suite("Search: where it should not fire")
struct SearchShouldNotFireTests {
    // MARK: Leaving .unlocked drops the index

    @Test(arguments: ["lock", "auto-lock", "sign-out"])
    func leavingUnlockedDropsTheIndexAndTheQuery(way: String) async {
        let harness = SessionHarness(accounts: ["migrated"])
        harness.puller.rows(harness.twoNotes("migrated"))
        await harness.signInAndUnlock("migrated")
        await harness.session.loadLibrary()
        let search = harness.session.library.search
        search.setQuery("first")
        await search.waitUntilSettled()
        #expect(search.outcome.notes?.map(\.id) == [uuid(LibraryRows.ids[0])])
        #expect(search.indexedIds.count == 2)

        switch way {
        case "lock":
            harness.session.lock()
        case "auto-lock":
            harness.session.sceneDidChange(to: .inactive)
            harness.session.sceneDidChange(to: .background)
            harness.clock.advance(by: AppSession.defaultAutoLockAfter + .seconds(1))
            harness.session.sceneDidChange(to: .inactive)
            harness.session.sceneDidChange(to: .active)
        default:
            await harness.session.signOut()
        }

        #expect(harness.session.screen != .unlocked)
        #expect(search.indexedIds.isEmpty)
        #expect(search.query.isEmpty)
        #expect(search.outcome == .all)

        search.setQuery("first")
        await search.waitUntilSettled()
        #expect(search.outcome == .ranked([], highlights: [:]), "a query after \(way) finds nothing")
    }

    @Test func aNewSignInStartsWithNoIndexFromTheLastUser() async {
        let harness = SessionHarness(accounts: ["migrated", "migrated-other-user"])
        harness.puller.rows(harness.twoNotes("migrated"))
        await harness.signInAndUnlock("migrated")
        await harness.session.loadLibrary()
        let search = harness.session.library.search
        search.setQuery("second")
        await search.waitUntilSettled()
        #expect(search.outcome.notes?.count == 1)

        await harness.session.signOut()
        await harness.signIn("migrated-other-user")
        #expect(harness.session.screen == .locked)

        #expect(search.indexedIds.isEmpty)
        #expect(search.query.isEmpty)
        search.setQuery("second")
        await search.waitUntilSettled()
        #expect(search.outcome.notes?.isEmpty == true)
    }

    @Test func aLockWhileTheIndexIsBuildingLeavesNoIndex() async {
        let gate = Gate()
        let search = LibrarySearch(calendar: SearchNotes.calendar, builder: gatedBuilder(gate))
        search.libraryDidLoad([SearchNotes.note(1, title: "Private fake title", content: "<p>Fake words</p>")])
        search.setQuery("private")
        await gate.untilArrived()
        #expect(search.isIndexing)
        #expect(search.outcome == .pending)

        search.clear()
        await gate.open()
        await search.waitUntilSettled()
        // Let the finished build hop to the main actor, if it were going to.
        for _ in 0..<10 { await Task.yield() }

        #expect(search.indexedIds.isEmpty)
        #expect(!search.isIndexing)
        #expect(search.outcome == .all)
        search.setQuery("private")
        await search.waitUntilSettled()
        #expect(search.outcome == .ranked([], highlights: [:]))
    }

    @Test func aBuildThatIgnoresCancellationIsStillDroppedAfterALock() async {
        // The generation check, on its own: this build runs in a task of its own, so
        // the lock's cancel does not reach it and it returns a whole index.
        let gate = Gate()
        let search = LibrarySearch(calendar: SearchNotes.calendar) { notes in
            await gate.pass()
            return await Task.detached { NoteSearchIndex.build(notes) }.value
        }
        search.libraryDidLoad([SearchNotes.note(1, title: "Private fake title")])
        await gate.untilArrived()
        search.clear()
        await gate.open()
        await search.waitUntilSettled()
        for _ in 0..<10 { await Task.yield() }

        #expect(search.indexedIds.isEmpty)
        search.setQuery("private")
        await search.waitUntilSettled()
        #expect(search.outcome == .ranked([], highlights: [:]))
    }

    @Test func aBuildCancelledPartWayReturnsNothing() async {
        let notes = (0..<500).map { SearchNotes.note($0, title: "Fake \($0)", content: "<p>Words</p>") }
        let task = Task.detached { () -> NoteSearchIndex? in
            withUnsafeCurrentTask { $0?.cancel() }
            return NoteSearchIndex.build(notes)
        }
        #expect(await task.value == nil)
    }

    @Test func aFailClosedReadDropsTheIndex() async {
        let harness = SessionHarness(accounts: ["migrated"])
        let rows = harness.twoNotes("migrated")
        var unsafe = rows
        unsafe.notes.append(LibraryRows.plaintext(id: LibraryRows.ids[2], userId: harness.userId("migrated")))
        harness.puller.then(.success(rows), .success(unsafe))
        await harness.signInAndUnlock("migrated")
        await harness.session.loadLibrary()
        let search = harness.session.library.search
        search.setQuery("fake")
        await search.waitUntilSettled()
        #expect(search.outcome.notes?.count == 2)

        await harness.session.loadLibrary()
        #expect(harness.session.library.state == .failed(.unsafeData))
        #expect(search.indexedIds.isEmpty)
        #expect(search.outcome == .all)
    }

    // MARK: Locked notes and the trash

    @Test func aLockedNoteNeverMatchesOnItsIdItsCiphertextOrItsEmptyTitle() async throws {
        let harness = SessionHarness(accounts: ["migrated"])
        let keys = harness.keys("migrated")
        let userId = harness.userId("migrated")
        let corrupted = LibraryRows.corrupted(id: LibraryRows.ids[0], keys: keys, userId: userId)
        let rows = PulledRows(notes: [
            corrupted,
            LibraryRows.encrypted(id: LibraryRows.ids[1], title: "Open fake note", content: "<p>Readable</p>", keys: keys, userId: userId),
        ])
        let notes = try LibraryBuilder.build(rows, keys: keys, userId: userId)
        #expect(notes.first { $0.id == uuid(LibraryRows.ids[0]) }?.decryptionFailed == true)

        let ciphertext = try #require(corrupted.encryptedPayload)
        let queries = [
            LibraryRows.ids[0],
            String(LibraryRows.ids[0].prefix(8)),
            String(ciphertext.prefix(12)),
            "\"\(ciphertext.prefix(12))\"",
            "Corrupted", // the title it was sealed with
            "Gone",      // and its body
            "untitled",
        ]
        for query in queries {
            let ids = await searchIds(notes, query)
            #expect(!ids.contains(uuid(LibraryRows.ids[0])), "a locked note matched \(query)")
        }

        let search = LibrarySearch(calendar: SearchNotes.calendar)
        search.libraryDidLoad(notes)
        await search.waitUntilSettled()
        #expect(search.indexedIds == [uuid(LibraryRows.ids[1])], "the locked note is not indexed")
    }

    @Test func noteIdsAreNotSearchableText() async {
        let notes = [SearchNotes.note(1, title: "Fake", content: "<p>Body</p>")]
        #expect(await searchIds(notes, "b0000000").isEmpty)
        #expect(await searchIds(notes, SearchNotes.id(1).value).isEmpty)
    }

    @Test func aLockedNoteStillShowsUnderAnOperatorOnlyQuery() async {
        // As on the web: operators read metadata, which a locked note still has.
        let locked = SearchNotes.note(1, pinned: true, locked: true)
        let open = SearchNotes.note(2, title: "Fake", pinned: false)
        #expect(await searchIds([locked, open], "is:pinned") == [locked.id])
        #expect(await searchIds([locked, open], "fake") == [open.id])
    }

    @Test func aNoteInTheTrashNeverAppears() async throws {
        let harness = SessionHarness(accounts: ["migrated"])
        let keys = harness.keys("migrated")
        let userId = harness.userId("migrated")
        let rows = PulledRows(notes: [
            LibraryRows.encrypted(id: LibraryRows.ids[0], title: "Trashed fake note", content: "<p>Faded words</p>", keys: keys, userId: userId, pinned: true, deletedAt: "2026-12-12T09:00:00+00:00"),
            LibraryRows.encrypted(id: LibraryRows.ids[1], title: "Kept fake note", content: "<p>Kept words</p>", keys: keys, userId: userId),
        ])
        harness.puller.rows(rows)
        await harness.signInAndUnlock("migrated")
        await harness.session.loadLibrary()
        let search = harness.session.library.search

        for query in ["trashed", "faded", "\"trashed fake\"", "is:pinned", "note", "words"] {
            search.setQuery(query)
            await search.waitUntilSettled()
            #expect(search.outcome.notes?.contains { $0.id == uuid(LibraryRows.ids[0]) } == false, "the trashed note came back for \(query)")
        }
        #expect(!search.indexedIds.contains(uuid(LibraryRows.ids[0])))
    }

    // MARK: Empty queries

    @Test(arguments: ["", " ", "   ", "\t\n", "\u{00A0}", "\u{3000}", "\u{FEFF}"])
    func anEmptyOrWhitespaceQueryShowsTheWholeLibrary(query: String) async {
        let notes = [SearchNotes.note(1, title: "Fake"), SearchNotes.note(2, title: "Other")]
        let outcome = await runSearch(notes, query)
        #expect(outcome == .all)
        #expect(!outcome.isEmptyResult)
    }

    @Test func aQueryThatParsesToNothingShowsTheWholeLibrary() async {
        // `tag:` and a bad date are ignored, leaving no filter and no text.
        let notes = [SearchNotes.note(1, title: "Fake"), SearchNotes.note(2, title: "Other")]
        let outcome = await runSearch(notes, "tag: before:notadate")
        #expect(outcome == .filtered(notes))
        #expect(!outcome.isEmptyResult)
    }

    @Test func noMatchesIsAnEmptyResultAndAnEmptyLibraryIsNot() async {
        let notes = [SearchNotes.note(1, title: "Fake")]
        #expect(await runSearch(notes, "zzzz").isEmptyResult)
        #expect(await runSearch(notes, "is:pinned").isEmptyResult)
        #expect(await runSearch([], "").isEmptyResult == false)
    }

    // MARK: Reloads

    @Test func aReloadWhileAQueryIsActiveRerunsItOverTheNewNotes() async {
        let gate = Gate()
        let builds = BuildCounter()
        let search = LibrarySearch(calendar: SearchNotes.calendar) { notes in
            if await builds.next() == 2 { await gate.pass() }
            return NoteSearchIndex.build(notes)
        }
        let first = [
            SearchNotes.note(1, title: "Harvest fake", content: "<p>One</p>"),
            SearchNotes.note(2, title: "Harvest other", content: "<p>Two</p>"),
        ]
        search.libraryDidLoad(first)
        search.setQuery("harvest")
        await search.waitUntilSettled()
        #expect(search.outcome.notes?.map(\.id) == [SearchNotes.id(1), SearchNotes.id(2)])

        // Note 1 is gone, note 2 no longer matches, note 3 is new and matches.
        let second = [
            SearchNotes.note(2, title: "Renamed fake", content: "<p>Two</p>"),
            SearchNotes.note(3, title: "Harvest new", content: "<p>Three</p>"),
        ]
        search.libraryDidLoad(second)
        await gate.untilArrived()
        // While the new index builds, nothing the library no longer holds is shown.
        let interim = search.outcome.notes ?? []
        #expect(!interim.contains { $0.id == SearchNotes.id(1) })
        #expect(interim.allSatisfy { shown in second.contains(shown) }, "interim rows are the current notes")

        await gate.open()
        await search.waitUntilSettled()
        #expect(search.outcome.notes?.map(\.id) == [SearchNotes.id(3)])
        #expect(search.query == "harvest")
    }

    @Test func aNewQueryDuringARebuildDoesNotShowTheOldQuerysResults() async {
        let gate = Gate()
        let builds = BuildCounter()
        let search = LibrarySearch(calendar: SearchNotes.calendar) { notes in
            if await builds.next() == 2 { await gate.pass() }
            return NoteSearchIndex.build(notes)
        }
        let notes = [
            SearchNotes.note(1, title: "Apple fake"),
            SearchNotes.note(2, title: "Pear fake"),
        ]
        search.libraryDidLoad(notes)
        search.setQuery("apple")
        await search.waitUntilSettled()
        #expect(search.outcome.notes?.map(\.id) == [SearchNotes.id(1)])

        search.libraryDidLoad(notes)
        await gate.untilArrived()
        #expect(search.outcome.notes?.map(\.id) == [SearchNotes.id(1)], "the same query keeps its results")

        search.setQuery("pear")
        #expect(search.outcome == .pending, "a new query does not show the old query's results")
        search.setQuery("apple")
        #expect(search.outcome == .pending, "nor does going back, once those results are gone")

        search.setQuery("pear")
        await gate.open()
        await search.waitUntilSettled()
        #expect(search.outcome.notes?.map(\.id) == [SearchNotes.id(2)])
    }

    @Test func aReloadThatLocksANoteDropsItFromResults() async {
        let search = LibrarySearch(calendar: SearchNotes.calendar)
        search.libraryDidLoad([SearchNotes.note(1, title: "Harvest fake")])
        search.setQuery("harvest")
        await search.waitUntilSettled()
        #expect(search.outcome.notes?.count == 1)

        search.libraryDidLoad([SearchNotes.note(1, locked: true)])
        #expect(search.outcome.notes?.isEmpty == true, "dropped at once, before the new index")
        await search.waitUntilSettled()
        #expect(search.outcome.notes?.isEmpty == true)
    }

    @Test func aLateSearchResultForAnOlderQueryIsDropped() async {
        let search = LibrarySearch(calendar: SearchNotes.calendar)
        search.libraryDidLoad([SearchNotes.note(1, title: "Apple fake"), SearchNotes.note(2, title: "Pear fake")])
        await search.waitUntilSettled()
        search.setQuery("apple")
        search.setQuery("pear")
        await search.waitUntilSettled()
        #expect(search.outcome.notes?.map(\.id) == [SearchNotes.id(2)])
    }

    // MARK: Operators without text

    @Test func anOperatorOnlyQueryDoesNotRunTheTextIndex() async {
        let search = LibrarySearch(calendar: SearchNotes.calendar)
        let notes = [
            SearchNotes.note(1, title: "Fake", pinned: true, tags: ["Journal"]),
            SearchNotes.note(2, title: "Other", tags: ["Journal"]),
        ]
        search.libraryDidLoad(notes)
        await search.waitUntilSettled()
        for query in ["is:pinned", "tag:journal", "before:2030-01 after:2020-01-01", "tag:Journal is:pinned"] {
            search.setQuery(query)
            await search.waitUntilSettled()
        }
        #expect(search.textSearchRuns == 0)
        #expect(search.outcome == .filtered([notes[0]]))

        search.setQuery("tag:journal fake")
        await search.waitUntilSettled()
        #expect(search.textSearchRuns == 1)
    }

    @Test func anOperatorOnlyQueryAnswersBeforeTheIndexIsBuilt() async {
        let gate = Gate()
        let search = LibrarySearch(calendar: SearchNotes.calendar, builder: gatedBuilder(gate))
        let notes = [SearchNotes.note(1, title: "Fake", pinned: true), SearchNotes.note(2, title: "Other")]
        search.libraryDidLoad(notes)
        search.setQuery("is:pinned")
        #expect(search.outcome == .filtered([notes[0]]))
        await gate.open()
        await search.waitUntilSettled()
    }

    // MARK: Calendars

    @Test(arguments: [Calendar.Identifier.buddhist, .japanese, .persian, .hebrew])
    func aNonGregorianCalendarDoesNotShiftDateFilters(identifier: Calendar.Identifier) async {
        var calendar = Calendar(identifier: identifier)
        calendar.timeZone = SearchNotes.calendar.timeZone
        let march = SearchNotes.note(1, title: "Fake march", updatedAt: SearchNotes.date(2026, 3, 15))
        let april = SearchNotes.note(2, title: "Fake april", updatedAt: SearchNotes.date(2026, 4, 2))
        let ids = { (query: String) async -> [LowercaseUUID] in
            (await runSearch([march, april], query, calendar: calendar)).notes?.map(\.id) ?? []
        }
        #expect(await ids("before:2026-03-15") == [march.id])
        #expect(await ids("after:2026-04") == [april.id])
        #expect(await ids("before:2026-03 fake") == [march.id])
    }

    // MARK: Nothing leaves memory

    @Test func theSearchCodeHasNoWayToDiskLogsThePasteboardOrAURL() throws {
        let core = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let app = core.deletingLastPathComponent().appendingPathComponent("Yidhan/Library")
        var files = try FileManager.default.contentsOfDirectory(at: core.appendingPathComponent("Sources/YidhanCore/Search"), includingPropertiesForKeys: nil)
        files += try FileManager.default.contentsOfDirectory(at: app, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("Search") }
        #expect(files.count >= 6, "found the search sources: \(files.map(\.lastPathComponent))")
        let banned = [
            "print(", "NSLog", "os_log", "Logger(", "UserDefaults", "FileManager", "write(to",
            "UIPasteboard", "NSPasteboard", "SceneStorage", "AppStorage", "Codable", "Encodable",
            "URL(", "URLSession", "SentrySDK", "userActivity", "NSUserActivity",
        ]
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            for word in banned {
                #expect(!source.contains(word), "\(file.lastPathComponent) uses \(word)")
            }
        }
    }
}

actor BuildCounter {
    private var count = 0
    func next() -> Int {
        count += 1
        return count
    }
}
