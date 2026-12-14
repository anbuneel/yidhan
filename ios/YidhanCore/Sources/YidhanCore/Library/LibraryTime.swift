import Foundation

/// Dates as the web's library shows and groups them.
public enum LibraryTime {
    /// Reads a Postgres timestamp as PostgREST sends it, with or without fractional
    /// seconds. Nil when it does not parse.
    public static func parse(_ text: String?) -> Date? {
        guard let text, !text.isEmpty else { return nil }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: text) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: text)
    }

    /// `formatRelativeTime` in `src/utils/formatTime.ts`, word for word, with one fix: at
    /// 28 and 29 days the web says "0 months ago"; this says "4 weeks ago". Past a year it
    /// falls back to the short date in the device's locale, as `toLocaleDateString` does.
    public static func relative(_ date: Date, now: Date, locale: Locale = .current) -> String {
        let diff = now.timeIntervalSince(date)
        let minutes = Int((diff / 60).rounded(.down))
        let hours = Int((diff / 3600).rounded(.down))
        let days = Int((diff / 86_400).rounded(.down))
        let weeks = Int((Double(days) / 7).rounded(.down))
        let months = Int((Double(days) / 30).rounded(.down))

        if minutes < 1 { return "Just now" }
        if minutes < 60 { return "\(minutes) minute\(minutes == 1 ? "" : "s") ago" }
        if hours < 24 { return "\(hours) hour\(hours == 1 ? "" : "s") ago" }
        if days == 1 { return "Yesterday" }
        if days < 7 { return "\(days) days ago" }
        if weeks == 1 { return "1 week ago" }
        if weeks < 4 || months < 1 { return "\(weeks) weeks ago" }
        if months == 1 { return "1 month ago" }
        if months < 12 { return "\(months) months ago" }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateStyle = .short
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }
}

/// The library's chapters, after `groupNotesByChapter` in `src/utils/temporalGrouping.ts`
/// with the default arrangement: chapters by last edit, newest edit first. Pinned notes
/// come first in their own chapter. Empty chapters are left out.
public enum LibraryChapter: String, CaseIterable, Sendable {
    case pinned, thisWeek, lastWeek, thisMonth, earlier, archive

    public var label: String {
        switch self {
        case .pinned: "Pinned"
        case .thisWeek: "This week"
        case .lastWeek: "Last week"
        case .thisMonth: "This month"
        case .earlier: "Earlier"
        case .archive: "Archive"
        }
    }

    /// `getChapterForDate`: whole local days between the date's day and today.
    public static func forDate(_ date: Date, now: Date, calendar: Calendar = .current) -> LibraryChapter {
        let today = calendar.startOfDay(for: now)
        let day = calendar.startOfDay(for: date)
        // The web divides milliseconds by a day and floors; across a clock change that
        // can be a fraction short, which floor turns into one day fewer. Same here.
        let days = Int((today.timeIntervalSince(day) / 86_400).rounded(.down))
        if days < 8 { return .thisWeek }
        if days < 15 { return .lastWeek }
        if days < 31 { return .thisMonth }
        if days < 91 { return .earlier }
        return .archive
    }
}

/// One chapter and its notes, in order.
public struct LibrarySection: Equatable, Sendable, Identifiable {
    public let chapter: LibraryChapter
    public let notes: [LibraryNote]
    public var id: String { chapter.rawValue }

    public init(chapter: LibraryChapter, notes: [LibraryNote]) {
        self.chapter = chapter
        self.notes = notes
    }

    /// Groups notes into chapters. Every note lands in exactly one chapter.
    public static func group(_ notes: [LibraryNote], now: Date, calendar: Calendar = .current) -> [LibrarySection] {
        var byChapter: [LibraryChapter: [LibraryNote]] = [:]
        for note in notes {
            let chapter = note.pinned ? .pinned : LibraryChapter.forDate(note.chapterDate, now: now, calendar: calendar)
            byChapter[chapter, default: []].append(note)
        }
        return LibraryChapter.allCases.compactMap { chapter in
            guard let notes = byChapter[chapter], !notes.isEmpty else { return nil }
            return LibrarySection(chapter: chapter, notes: notes.sorted(by: LibraryNote.newestEditFirst))
        }
    }
}
