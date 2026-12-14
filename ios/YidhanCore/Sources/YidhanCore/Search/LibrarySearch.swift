import Foundation
import Observation

/// Search over the library that is open, after `useNoteSearchResults` on the web.
///
/// `Library` owns one and drives it: every load hands it the new notes, and `clear()`
/// runs whenever the library is cleared (lock, auto-lock, sign-out, a new sign-in) or
/// fails closed. Clearing drops the index, the query and the results, and a build or a
/// search still running is cancelled and its result thrown away. The index holds
/// plaintext and lives only here, in memory.
///
/// The index is built off the main actor after each load, and each free-text search
/// runs off the main actor too, so typing never waits for either. An operator-only
/// query is a plain filter and never touches the index.
@MainActor
@Observable
public final class LibrarySearch {
    /// The query as typed.
    public private(set) var query = ""
    /// What the library shows for the query.
    public private(set) var outcome: SearchOutcome = .all
    /// The index is being built for the latest load.
    public private(set) var isIndexing = false

    typealias Builder = @Sendable ([LibraryNote]) async -> NoteSearchIndex?

    @ObservationIgnored private var notes: [LibraryNote] = []
    @ObservationIgnored private var index: NoteSearchIndex? = .empty
    /// Bumped by every load and every clear. A build or search started under an older
    /// generation is dropped when it finishes.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var queryRevision = 0
    /// The query the `.ranked` outcome on screen answers. Old results are kept through a
    /// reload only while the query is still this one.
    @ObservationIgnored private var rankedQuery: String?
    @ObservationIgnored private var indexTask: Task<Void, Never>?
    @ObservationIgnored private var queryTask: Task<Void, Never>?
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let builder: Builder
    /// How many free-text searches ran against the index. For tests.
    @ObservationIgnored private(set) var textSearchRuns = 0

    public convenience init() {
        self.init(calendar: .current)
    }

    init(calendar: Calendar, builder: @escaping Builder = { NoteSearchIndex.build($0) }) {
        self.calendar = SearchQueryFilters.gregorian(in: calendar)
        self.builder = builder
    }

    /// Sets the query and shows its results.
    public func setQuery(_ text: String) {
        // Compared by code points: a composed and a decomposed query are different.
        guard !text.utf8.elementsEqual(query.utf8) else { return }
        query = text
        queryRevision += 1
        refresh()
    }

    /// "Clear search": empties the query, so the whole library shows.
    public func clearQuery() {
        setQuery("")
    }

    // MARK: Driven by Library

    /// The library loaded these notes, first time or again. Results already on screen
    /// keep only the notes the library still holds until the new index answers.
    func libraryDidLoad(_ notes: [LibraryNote]) {
        cancelTasks()
        generation += 1
        self.notes = notes
        index = nil
        if case .ranked(let shown, let highlights) = outcome {
            let current = Dictionary(notes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let kept = shown.compactMap { current[$0.id] }.filter { !$0.decryptionFailed }
            outcome = .ranked(kept, highlights: highlights.filter { id, _ in kept.contains { $0.id == id } })
        }
        startIndexing()
        refresh()
    }

    /// Drops the notes, the index, the query and the results. What is left is an empty
    /// index over no notes, so a query typed now finds nothing.
    func clear() {
        cancelTasks()
        generation += 1
        notes = []
        index = .empty
        query = ""
        outcome = .all
        rankedQuery = nil
        isIndexing = false
    }

    // MARK: Inside

    private func cancelTasks() {
        indexTask?.cancel()
        queryTask?.cancel()
        indexTask = nil
        queryTask = nil
    }

    private func startIndexing() {
        let notes = notes
        let started = generation
        guard notes.contains(where: { !$0.decryptionFailed }) else {
            index = .empty
            isIndexing = false
            return
        }
        isIndexing = true
        let builder = builder
        indexTask = Task.detached(priority: .userInitiated) { [weak self] in
            let built = await builder(notes)
            await self?.indexDidBuild(built, generation: started)
        }
    }

    private func indexDidBuild(_ built: NoteSearchIndex?, generation started: Int) {
        guard started == generation, let built else { return }
        index = built
        isIndexing = false
        refresh()
    }

    private func refresh() {
        queryTask?.cancel()
        queryTask = nil
        guard !SearchText.jsTrim(query).isEmpty else {
            outcome = .all
            return
        }
        let parsed = ParsedSearchQuery.parse(query)
        if parsed.textTerms.isEmpty {
            outcome = NoteSearch.filtered(parsed, notes: notes, calendar: calendar)
            return
        }
        guard let index else {
            // Results from before a reload stay, trimmed to the current notes, but only
            // for the query they answer. A new query waits for the index.
            if case .ranked = outcome, let rankedQuery, rankedQuery.utf8.elementsEqual(query.utf8) { return }
            outcome = .pending
            return
        }
        textSearchRuns += 1
        let notes = notes
        let calendar = calendar
        let revision = queryRevision
        let started = generation
        let asked = query
        queryTask = Task.detached(priority: .userInitiated) { [weak self] in
            let result = NoteSearch.ranked(parsed, notes: notes, index: index, calendar: calendar)
            guard !Task.isCancelled else { return }
            await self?.searchDidFinish(result, for: asked, revision: revision, generation: started)
        }
    }

    private func searchDidFinish(_ result: SearchOutcome, for asked: String, revision: Int, generation started: Int) {
        guard revision == queryRevision, started == generation else { return }
        outcome = result
        rankedQuery = asked
    }

    // MARK: For tests

    /// Waits until no build or search is running.
    func waitUntilSettled() async {
        while true {
            let building = indexTask
            let searching = queryTask
            await building?.value
            await searching?.value
            if building == indexTask && searching == queryTask { return }
        }
    }

    var hasIndex: Bool { index != nil }
    var indexedIds: [LowercaseUUID] { index?.documentIds ?? [] }
}

#if DEBUG
extension LibrarySearch {
    /// For the debug gallery: a search over made-up notes, with no session.
    public static func gallery(notes: [LibraryNote], query: String) -> LibrarySearch {
        let search = LibrarySearch()
        search.libraryDidLoad(notes)
        search.setQuery(query)
        return search
    }
}
#endif
