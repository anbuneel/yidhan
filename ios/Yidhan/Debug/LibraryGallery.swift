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
/// empty-refresh-failed, reader, cover.
struct LibraryGallery: View {
    let state: String

    static var requestedState: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-LibraryGallery"), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    var body: some View {
        switch state {
        case "library": screen(.loaded(notes: LibraryFixtures.notes, refreshFailure: nil))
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
        default: Text(verbatim: "Unknown gallery state: \(state)")
        }
    }

    private func screen(_ state: Library.State, path: [LowercaseUUID] = []) -> some View {
        LibraryScreen(
            state: state,
            isRefreshing: false,
            now: LibraryFixtures.now,
            noteForReading: { id in
                guard case .loaded(let notes, _) = state else { return nil }
                return notes.first { $0.id == id && !$0.decryptionFailed }
            },
            onLoad: {},
            onLock: {},
            onSignOut: {},
            initialPath: path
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
        note(5, title: "Recipe: lentil soup", content: "<p>Onion, carrot, celery. Red lentils, stock, lemon at the end.</p>", daysAgo: 10),
        note(6, title: "Trip ideas", content: "<p>Coast path in May. Book the hostel early.</p>", daysAgo: 45),
        note(7, title: "Old draft", content: "<p>Kept for the opening line.</p>", daysAgo: 200),
    ]

    static var notesWithLockedFirst: [LibraryNote] {
        [locked] + notes.filter { !$0.pinned }
    }
}
#endif
