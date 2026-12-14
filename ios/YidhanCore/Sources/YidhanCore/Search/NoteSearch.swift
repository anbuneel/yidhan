import Foundation

/// What the library shows for a query.
public enum SearchOutcome: Equatable, Sendable {
    /// No query: the whole library, in its chapters.
    case all
    /// Operators only (`is:pinned`, `tag:journal`): the notes that pass, still in their
    /// chapters. There is nothing to rank by.
    case filtered([LibraryNote])
    /// Free text: one ranked section. `highlights` holds, per note, the index terms that
    /// matched (or the phrase, for a quoted term), for the title and snippet.
    case ranked([LibraryNote], highlights: [LowercaseUUID: [String]])
    /// Free text while the index is still being built.
    case pending

    /// The notes the outcome shows, or nil for `.all` and `.pending`.
    public var notes: [LibraryNote]? {
        switch self {
        case .all, .pending: nil
        case .filtered(let notes), .ranked(let notes, _): notes
        }
    }

    /// True when a search ran and found nothing: "No matching notes".
    public var isEmptyResult: Bool { notes?.isEmpty ?? false }
}

/// The words of the search screens, from the web (`ChapteredLibrary.tsx`, `Header.tsx`).
public enum SearchCopy {
    public static let prompt = "Search notes..."
    public static let noMatches = "No matching notes"
    public static let clear = "Clear search"
    public static let searching = "Searching your notes"

    /// What a screen reader hears once typing stops.
    public static func announcement(count: Int) -> String {
        switch count {
        case 0: "No matching notes."
        case 1: "1 note matches"
        default: "\(count) notes match"
        }
    }
}

/// The ranking and filtering of `useNoteSearchResults` in `useNoteSearch.ts`.
public enum NoteSearch {
    /// Runs a parsed query with free text over the index and the current notes. Notes
    /// the library no longer holds, and locked notes, never come back.
    public static func ranked(_ query: ParsedSearchQuery, notes: [LibraryNote], index: NoteSearchIndex, calendar: Calendar = .current) -> SearchOutcome {
        let calendar = SearchQueryFilters.gregorian(in: calendar)
        let notesById = Dictionary(notes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var shown: [LibraryNote] = []
        var highlights: [LowercaseUUID: [String]] = [:]
        for match in rankedMatches(query.textTerms, index: index) {
            guard let note = notesById[match.id], !note.decryptionFailed,
                  query.filters.matches(note, calendar: calendar) else { continue }
            shown.append(note)
            highlights[note.id] = match.terms
        }
        return .ranked(shown, highlights: highlights)
    }

    /// An operator-only query. The text index is not touched.
    public static func filtered(_ query: ParsedSearchQuery, notes: [LibraryNote], calendar: Calendar = .current) -> SearchOutcome {
        let calendar = SearchQueryFilters.gregorian(in: calendar)
        return .filtered(notes.filter { query.filters.matches($0, calendar: calendar) })
    }

    struct RankedMatch: Equatable {
        let id: LowercaseUUID
        var score: Double
        var titleMatches: Int
        var terms: [String]
    }

    /// `rankedTextMatches`: every term must match; title matches rank first, then score,
    /// then id.
    static func rankedMatches(_ terms: [SearchTextTerm], index: NoteSearchIndex) -> [RankedMatch] {
        var matches: [Int32: RankedMatch]?
        for term in terms {
            var termMatches: [Int32: RankedMatch] = [:]
            for (number, hit) in index.search(term) {
                let document = index.documents[Int(number)]
                if term.quoted, !contains(document.titleLower, term.normalized), !contains(document.contentLower, term.normalized) {
                    continue
                }
                let titleMatch = term.quoted
                    ? contains(document.titleLower, term.normalized)
                    : hit.match.values.contains { $0.contains(.title) }
                termMatches[number] = RankedMatch(
                    id: document.id,
                    score: hit.score,
                    titleMatches: titleMatch ? 1 : 0,
                    terms: term.quoted ? [term.normalized] : hit.match.keys.sorted().map(index.termText)
                )
            }
            guard var aggregate = matches else {
                matches = termMatches
                continue
            }
            for (number, existing) in aggregate {
                guard let next = termMatches[number] else {
                    aggregate[number] = nil
                    continue
                }
                var merged = existing
                merged.score += next.score
                merged.titleMatches += next.titleMatches
                for text in next.terms where !merged.terms.contains(text) { merged.terms.append(text) }
                aggregate[number] = merged
            }
            matches = aggregate
        }
        return (matches ?? [:]).values.sorted { left, right in
            if left.titleMatches != right.titleMatches { return left.titleMatches > right.titleMatches }
            if left.score != right.score { return left.score > right.score }
            return left.id.value < right.id.value
        }
    }

    /// JavaScript's `includes` on two lowercased strings: a code-point substring test,
    /// done on UTF-8 bytes, which gives the same answer.
    static func contains(_ haystack: String, _ needle: String) -> Bool {
        if needle.isEmpty { return true }
        var haystack = haystack
        var needle = needle
        return haystack.withUTF8 { hay in
            needle.withUTF8 { pin in
                guard pin.count <= hay.count, let hayBase = hay.baseAddress, let pinBase = pin.baseAddress else { return false }
                return memmem(hayBase, hay.count, pinBase, pin.count) != nil
            }
        }
    }
}
