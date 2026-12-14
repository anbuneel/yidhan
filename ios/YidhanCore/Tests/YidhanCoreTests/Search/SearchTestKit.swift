import Foundation
import Testing
@testable import YidhanCore

// Shared by the search tests. Every note, title and id here is made up.

enum SearchNotes {
    static func id(_ n: Int) -> LowercaseUUID {
        uuid(String(format: "b0000000-0000-4000-8000-%012d", n))
    }

    static func note(
        _ n: Int,
        title: String = "",
        content: String = "",
        updatedAt: Date = Date(timeIntervalSince1970: 1_780_000_000),
        pinned: Bool = false,
        tags: [String] = [],
        locked: Bool = false
    ) -> LibraryNote {
        LibraryNote(
            id: id(n),
            title: locked ? "" : title,
            content: locked ? "" : content,
            decryptionFailed: locked,
            pinned: pinned,
            createdAt: updatedAt,
            updatedAt: updatedAt,
            tags: tags.map { LibraryTag(id: "tag-\($0)", name: $0) },
            preview: locked ? nil : NotePreview.make(title: title, content: content)
        )
    }

    /// A fixed calendar, so date tests do not depend on the Mac's time zone.
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }()

    static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }
}

/// Runs one query the way the library does, and waits for the answer.
@MainActor
func runSearch(_ notes: [LibraryNote], _ query: String, calendar: Calendar = SearchNotes.calendar) async -> SearchOutcome {
    let search = LibrarySearch(calendar: calendar)
    search.libraryDidLoad(notes)
    search.setQuery(query)
    await search.waitUntilSettled()
    return search.outcome
}

@MainActor
func searchIds(_ notes: [LibraryNote], _ query: String) async -> [LowercaseUUID] {
    let outcome = await runSearch(notes, query)
    switch outcome {
    case .all: return notes.map(\.id)
    case .pending: Issue.record("the search did not settle"); return []
    case .filtered(let shown), .ranked(let shown, _): return shown.map(\.id)
    }
}

/// A build that waits at a gate, so a test can lock while the index is being built.
func gatedBuilder(_ gate: Gate) -> LibrarySearch.Builder {
    { notes in
        await gate.pass()
        return NoteSearchIndex.build(notes)
    }
}

/// UTF-16 order, as JavaScript's default `sort` uses.
func jsSorted(_ strings: [String]) -> [String] {
    strings.sorted { Array($0.utf16).lexicographicallyPrecedes(Array($1.utf16)) }
}

/// Equal by code points, as JavaScript compares strings.
func jsEqual(_ left: [String], _ right: [String]) -> Bool {
    left.count == right.count && zip(left, right).allSatisfy { $0.utf8.elementsEqual($1.utf8) }
}
