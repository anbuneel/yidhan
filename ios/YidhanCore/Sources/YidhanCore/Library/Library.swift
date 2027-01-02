import Foundation
import Observation

/// Why the library could not be shown.
public enum LibraryFailure: Error, Equatable, Sendable {
    /// No connection.
    case offline
    /// The server failed, or a page of the pull failed.
    case server
    /// A row broke the encryption invariant. Nothing is shown (fails closed).
    case unsafeData
}

/// The words the library screens use. The empty state and the locked card are the web's
/// (`ChapteredLibrary.tsx`, `LockedNoteCard.tsx`); the phone cannot write yet, so the
/// empty state points to the web.
public enum LibraryCopy {
    public static let title = "Library"
    public static let emptyTitle = "Your notes await"
    public static let emptyBody = "Write a note to get started."
    public static let loading = "Opening your notes"
    public static let retry = "Try again"
    public static let lockNow = "Lock now"
    public static let signOut = "Sign out"

    /// A chapter's heading, read aloud: "March, 21 notes".
    public static func chapter(_ label: String, count: Int) -> String { "\(label), \(count) note\(count == 1 ? "" : "s")" }
    public static let chapterOpen = "Expanded"
    public static let chapterFolded = "Collapsed"

    public static let lockedTitle = "This note could not be opened"
    public static let lockedBody = "It is still here and it is still encrypted — this device just could not unlock it. Your other notes are unaffected."
    public static let lockedAccessibilityLabel = "A note that could not be opened"

    public static func lockedSaved(_ relative: String) -> String { "Last saved \(relative)" }

    public static func failureTitle(_ failure: LibraryFailure) -> String {
        switch failure {
        case .offline: "You are offline"
        case .server: "Your notes did not load"
        case .unsafeData: "Your notes could not be shown"
        }
    }

    public static func failureBody(_ failure: LibraryFailure) -> String {
        switch failure {
        case .offline: "Connect to the internet, then try again."
        case .server: "Something went wrong on the server. Try again in a moment."
        // The web's toast for the same failure (`useNotesSync.ts`).
        case .unsafeData: "Could not decrypt your notes. Lock and unlock your vault, then try again."
        }
    }

    /// One line over a list that is still shown after a refresh failed.
    public static func refreshFailed(_ failure: LibraryFailure) -> String {
        switch failure {
        case .offline: "You are offline. These are the notes from the last time they loaded."
        case .server, .unsafeData: "Your notes did not refresh. These are the notes from the last time they loaded."
        }
    }
}

/// The decrypted library, in memory only, for the session that is unlocked.
///
/// `AppSession` owns it, starts every load, and clears it whenever the session leaves
/// `.unlocked`: lock, auto-lock, sign-out, a new sign-in. A load that finishes after a
/// clear is dropped, by the session's epoch and by this type's own generation count.
/// Nothing here is written to disk, logged, or put on the pasteboard.
@MainActor
@Observable
public final class Library {
    public enum State: Equatable, Sendable {
        /// Nothing loaded: locked, signed out, or not started.
        case idle
        /// The first load is running.
        case loading
        /// The whole library, decrypted. `refreshFailure` is set when a later refresh
        /// failed and this list is the last one that loaded whole.
        case loaded(notes: [LibraryNote], refreshFailure: LibraryFailure?)
        case failed(LibraryFailure)
    }

    public private(set) var state: State = .idle
    /// A pull to refresh is running over a loaded list.
    public private(set) var isRefreshing = false
    /// Search over these notes. Cleared with them.
    public let search = LibrarySearch()
    /// The tag filter (172-1), in the order the tags were chosen, as on the web. A note
    /// shows when it has every one. Cleared with the notes. Search runs over the
    /// filtered notes only, as the web's search runs over `tagFilteredNotes`.
    public private(set) var selectedTagIds: [String] = []

    @ObservationIgnored private(set) var generation = 0
    /// Counts clears only: a lock, sign-out or new sign-in, never a refresh. Work that
    /// must not outlive the notes it read (an export) checks this, since `generation`
    /// also moves on every sync refresh.
    @ObservationIgnored private(set) var clears = 0

    public init() {}

    /// The notes on screen. Empty unless loaded.
    public var notes: [LibraryNote] {
        if case .loaded(let notes, _) = state { return notes }
        return []
    }

    /// The notes the tag filter lets through. `notes` stays the whole library: export
    /// reads that, never this.
    public var visibleNotes: [LibraryNote] {
        TagFilter.apply(notes, selected: selectedTagIds)
    }

    /// Every tag on a loaded note, by name. The filter row of an account with no local
    /// store shows these.
    public var tagsInNotes: [LibraryTag] {
        var seen: [String: LibraryTag] = [:]
        for note in notes { for tag in note.tags where seen[tag.id] == nil { seen[tag.id] = tag } }
        return seen.values.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
    }

    /// Adds or removes one tag from the filter. The query stays.
    public func toggleTagFilter(_ tagId: String) {
        guard case .loaded = state else { return }
        if let index = selectedTagIds.firstIndex(of: tagId) {
            selectedTagIds.remove(at: index)
        } else {
            selectedTagIds.append(tagId)
        }
        search.libraryDidLoad(visibleNotes)
    }

    /// "All notes" and "Search all notes": drops the filter, keeps the query.
    public func clearTagFilter() {
        guard !selectedTagIds.isEmpty else { return }
        selectedTagIds = []
        search.libraryDidLoad(visibleNotes)
    }

    /// Drops filter tags that no longer exist, as the web does when a tag is deleted.
    public func pruneTagFilter(to tagIds: Set<String>) {
        let kept = selectedTagIds.filter(tagIds.contains)
        guard kept.count != selectedTagIds.count else { return }
        selectedTagIds = kept
        if case .loaded = state { search.libraryDidLoad(visibleNotes) }
    }

    /// The note to open in the reader, or nil when there is none: a locked note never
    /// opens, and nothing opens once the library is cleared.
    public func noteForReading(_ id: LowercaseUUID) -> LibraryNote? {
        guard let note = notes.first(where: { $0.id == id }), !note.decryptionFailed else { return nil }
        return note
    }

    /// Drops every decrypted note.
    func clear() {
        generation += 1
        clears += 1
        state = .idle
        isRefreshing = false
        selectedTagIds = []
        search.clear()
    }

    /// Marks the start of a load and returns its generation.
    func beginLoad() -> Int {
        generation += 1
        if case .loaded = state {
            isRefreshing = true
        } else {
            state = .loading
        }
        return generation
    }

    /// Applies a load's result, unless a clear or a newer load came since.
    func finishLoad(_ generation: Int, with result: Result<[LibraryNote], LibraryFailure>) {
        guard generation == self.generation else { return }
        isRefreshing = false
        switch result {
        case .success(let notes):
            state = .loaded(notes: notes, refreshFailure: nil)
            search.libraryDidLoad(visibleNotes)
        case .failure(.unsafeData):
            // Fails closed: a list loaded earlier goes too.
            state = .failed(.unsafeData)
            selectedTagIds = []
            search.clear()
        case .failure(let failure):
            if case .loaded(let notes, _) = state {
                state = .loaded(notes: notes, refreshFailure: failure)
            } else {
                state = .failed(failure)
            }
        }
    }
}

/// The App Switcher snapshot is taken after the scene stops being active, so the cover
/// goes up for every phase but `.active`. It only covers: it does not lock and does not
/// clear the library. Auto-lock stays tied to the background (`AppSession`).
public enum AppPhase: Sendable, Equatable {
    case active, inactive, background
}

public enum PrivacyCover {
    public static func isShown(in phase: AppPhase) -> Bool {
        phase != .active
    }
}
