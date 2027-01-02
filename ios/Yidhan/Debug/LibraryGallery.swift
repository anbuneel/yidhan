#if DEBUG
import SwiftUI
import YidhanCore

/// A debug-only way to open the library in a given state, with fixture notes, for
/// screenshots without a server or keys. Compiled out of release builds. The notes are
/// made up here; no real note is in the repo.
///
///     xcrun simctl launch booted com.yidhan.app -LibraryGallery library
///
/// States: library, locked, empty, loading, offline, server-error, unsafe, refresh-failed,
/// empty-refresh-failed, reader, cover, and for search (172-2) search, search-operator,
/// search-empty, search-locked, and sign-out-confirm (the sign-out confirmation, three
/// notes not yet sent), tag-filter (the filter bar, "Journal" selected), tag-filter-all,
/// months (the older chapters, folded), and for the card view cards, cards-locked, cards-search and list. recovery-reminder (the
/// line for an account with no recovery key).
struct LibraryGallery: View {
    let state: String
    /// The View menu's choice in a gallery run, in memory only.
    @State private var chosenView: LibraryViewChoice?

    static var requestedState: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-LibraryGallery"), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    var body: some View {
        switch state {
        case "library": screen(.loaded(notes: LibraryFixtures.notes, refreshFailure: nil))
        // The sign-out confirmation over the library: three notes not yet sent.
        case "sign-out-confirm":
            screen(.loaded(notes: LibraryFixtures.notes, refreshFailure: nil))
                .signOutConfirmation(.notes(3), onConfirm: {}, onCancel: {})
        case "locked": screen(.loaded(notes: LibraryFixtures.notesWithLockedFirst, refreshFailure: nil))
        case "empty": screen(.loaded(notes: [], refreshFailure: nil))
        case "loading": screen(.loading)
        case "offline": screen(.failed(.offline))
        case "server-error": screen(.failed(.server))
        case "unsafe": screen(.failed(.unsafeData))
        case "refresh-failed": screen(.loaded(notes: LibraryFixtures.notes, refreshFailure: .offline))
        case "empty-refresh-failed": screen(.loaded(notes: [], refreshFailure: .offline))
        case "reader": screen(.loaded(notes: LibraryFixtures.notes, refreshFailure: nil), path: [LibraryFixtures.readerNoteId])
        case "cover": PrivacyCoverView()
        case "search": screen(.loaded(notes: LibraryFixtures.notes, refreshFailure: nil), query: "soup lentl")
        case "search-operator": screen(.loaded(notes: LibraryFixtures.notes, refreshFailure: nil), query: "tag:journal")
        case "search-empty": screen(.loaded(notes: LibraryFixtures.notes, refreshFailure: nil), query: "sundial")
        case "search-locked": screen(.loaded(notes: LibraryFixtures.notesWithLockedFirst, refreshFailure: nil), query: "the")
        case "tag-filter": screen(.loaded(notes: LibraryFixtures.notes, refreshFailure: nil), tagFilter: LibraryFixtures.tagFilter(selecting: "Journal"), sync: LibraryFixtures.newNoteOnly)
        case "tag-filter-all": screen(.loaded(notes: LibraryFixtures.notes, refreshFailure: nil), tagFilter: LibraryFixtures.tagFilter(selecting: nil), sync: LibraryFixtures.newNoteOnly)
        case "months": screen(.loaded(notes: LibraryFixtures.manyNotes, refreshFailure: nil), sync: LibraryFixtures.newNoteOnly, view: .cards, now: LibraryFixtures.march)
        // Cards (172 card view): the library as cards, with the View menu, which switches.
        case "cards": screen(.loaded(notes: LibraryFixtures.notes, refreshFailure: nil), tagFilter: LibraryFixtures.tagFilter(selecting: nil), sync: LibraryFixtures.newNoteOnly, view: .cards)
        case "cards-locked": screen(.loaded(notes: LibraryFixtures.notesWithLockedFirst, refreshFailure: nil), view: .cards)
        case "cards-search": screen(.loaded(notes: LibraryFixtures.notes, refreshFailure: nil), query: "soup lentl", view: .cards)
        case "list": screen(.loaded(notes: LibraryFixtures.notes, refreshFailure: nil), tagFilter: LibraryFixtures.tagFilter(selecting: nil), sync: LibraryFixtures.newNoteOnly, view: .list)
        case "recovery-reminder":
            screen(.loaded(notes: LibraryFixtures.notes, refreshFailure: nil), tagFilter: LibraryFixtures.tagFilter(selecting: nil), sync: LibraryFixtures.newNoteOnly, view: .cards, reminder: true)
        default: Text(verbatim: "Unknown gallery state: \(state)")
        }
    }

    /// One search per gallery state, kept so a redraw does not start it again.
    private static var searches: [String: LibrarySearch] = [:]

    private static func search(for state: String, notes: [LibraryNote], query: String) -> LibrarySearch {
        if let search = searches[state] { return search }
        let search = LibrarySearch.gallery(notes: notes, query: query)
        searches[state] = search
        return search
    }

    private func screen(_ state: Library.State, path: [LowercaseUUID] = [], query: String = "", tagFilter: LibraryTagFilter? = nil, sync: LibrarySyncActions? = nil, view: LibraryViewChoice? = nil, reminder: Bool = false, now: Date = LibraryFixtures.now) -> some View {
        let notes: [LibraryNote]
        if case .loaded(let loaded, _) = state { notes = loaded } else { notes = [] }
        return LibraryScreen(
            state: state,
            isRefreshing: false,
            now: now,
            noteForReading: { id in
                guard case .loaded(let notes, _) = state else { return nil }
                return notes.first { $0.id == id && !$0.decryptionFailed }
            },
            onLoad: {},
            onLock: {},
            onSignOut: {},
            search: Self.search(for: self.state, notes: notes, query: query),
            // Shows the Settings item, so search and the menu are seen together.
            onSettings: {},
            sync: sync,
            tagFilter: tagFilter,
            viewSwitch: view.map { _ in LibraryViewSwitch(current: chosenView ?? view ?? .default) { chosenView = $0 } },
            recoveryReminder: reminder ? RecoveryReminderActions(onMake: {}, onNotNow: {}) : nil,
            initialPath: path
        )
    }
}

extension LibraryFixtures {
    /// The fixture notes' tags as a filter bar, one tag selected (or none: "All notes")
    /// and "+ Tag" shown. It does not respond to taps: it is for a screenshot.
    static func tagFilter(selecting name: String?) -> LibraryTagFilter {
        let names = Array(Set(notes.flatMap { $0.tags.map(\.name) })).sorted()
        let tags = names.map { LibraryTag(id: "gallery-tag-\($0)", name: $0) }
        return LibraryTagFilter(
            tags: tags,
            selected: name.map { ["gallery-tag-\($0)"] } ?? [],
            visibleNotes: name.map { name in notes.filter { $0.tags.contains { $0.name == name } } } ?? notes,
            toggle: { _ in },
            clear: {},
            prune: { _ in },
            onAddTag: {},
            onEditTag: nil
        )
    }

    /// Enough of the sync actions to show the New note button. It opens nothing.
    static var newNoteOnly: LibrarySyncActions {
        LibrarySyncActions(
            onNewNote: { nil },
            destination: { _ in AnyView(EmptyView()) },
            databaseBehind: nil,
            onCheckAgain: {}
        )
    }
}

enum LibraryFixtures {
    static let now = Date()

    static let readerNoteId = id(1)

    static func id(_ n: Int) -> LowercaseUUID {
        LowercaseUUID(String(format: "e0000000-0000-4000-8000-%012d", n))!
    }

    static func note(_ n: Int, title: String, content: String, daysAgo: Double, pinned: Bool = false, tags: [String] = []) -> LibraryNote {
        LibraryNote(
            id: id(n),
            title: title,
            content: content,
            decryptionFailed: false,
            pinned: pinned,
            createdAt: now.addingTimeInterval(-daysAgo * 86_400 - 3600),
            updatedAt: now.addingTimeInterval(-daysAgo * 86_400),
            tags: tags.enumerated().map { LibraryTag(id: "tag-\($0.offset)", name: $0.element) },
            preview: NotePreview.make(title: title, content: content)
        )
    }

    static let locked = LibraryNote(
        id: id(99), title: "", content: "", decryptionFailed: true, pinned: false,
        createdAt: now.addingTimeInterval(-3 * 86_400), updatedAt: now.addingTimeInterval(-2 * 86_400),
        tags: [], preview: nil
    )

    static let notes: [LibraryNote] = [
        note(1, title: "Garden plan", content: """
            <p>Beds along the south fence get the <strong>tomatoes</strong> and the <em>basil</em>.</p>
            <ul><li><p>Order seed potatoes</p></li><li><p>Fix the water butt</p></li></ul>
            <blockquote><p>Plant when the soil is warm to the hand.</p></blockquote>
            <p>A <a href="javascript:alert(1)">script link</a> that opens nothing, and <a href="https://example.com">a safe one</a>.</p>
            """, daysAgo: 0.02, pinned: true, tags: ["Home", "Garden", "Spring"]),
        note(2, title: "", content: "<p>Untitled notes show their first line as the title</p><p>And the preview starts at the second line, cut with an ellipsis when it runs long enough to need one.</p>", daysAgo: 0.2, tags: ["Journal"]),
        note(3, title: "Reading list", content: "<p>Short stories first, then the long novel over the winter.</p>", daysAgo: 1),
        note(4, title: "Meeting notes", content: "<p>Agree the scope, then the dates. Nothing else on the agenda.</p>", daysAgo: 4, tags: ["Work"]),
        note(8, title: "", content: "<p>Soup for the week</p><p>Make a big pot on Sunday: lentils, carrot and a squeeze of lemon. It keeps for days.</p>", daysAgo: 6, tags: ["Journal", "Kitchen"]),
        note(5, title: "Recipe: lentil soup", content: "<p>Onion, carrot, celery. Red lentils, stock, lemon at the end.</p>", daysAgo: 10),
        note(6, title: "Trip ideas", content: "<p>Coast path in May. Book the hostel early.</p>", daysAgo: 45),
        note(7, title: "Old draft", content: "<p>Kept for the opening line.</p>", daysAgo: 200),
    ]

    /// 20 March 2027, and a library that goes back two years from it.
    static let march = LibraryTime.parse("2027-03-20T12:00:00+00:00")!

    static var manyNotes: [LibraryNote] {
        let titles = ["A letter to Mira", "Packing for Kodaikanal", "The second draft", "Notes on the harvest", "Call with the press", "The house, in lists", "Lemon rice for the train"]
        let daysAgo: [Double] = [0.1, 2, 9, 10, 12, 15, 16, 24, 26, 30, 33, 40, 51, 55, 60, 70, 90, 120, 150, 200, 260, 300, 400, 500, 700]
        return daysAgo.enumerated().map { index, days in
            let date = march.addingTimeInterval(-days * 86_400)
            let title = titles[index % titles.count], content = "<p>A made-up note, for the picture.</p>"
            return LibraryNote(
                id: id(100 + index), title: title, content: content, decryptionFailed: false, pinned: index == 0,
                createdAt: date, updatedAt: date, tags: [], preview: NotePreview.make(title: title, content: content)
            )
        }
    }

    static var notesWithLockedFirst: [LibraryNote] {
        [locked] + notes.filter { !$0.pinned }
    }
}
#endif
