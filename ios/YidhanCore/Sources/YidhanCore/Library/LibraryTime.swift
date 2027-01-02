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

    /// `formatRelativeTime` in `src/utils/formatTime.ts`, word for word. Past a year
    /// it falls back to the short date in the device's locale, as `toLocaleDateString` does.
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

/// The library's chapters, after `src/utils/temporalGrouping.ts` with the default
/// arrangement: Pinned, This week, each month of this year, then each past year, by last
/// edit, newest first. Empty chapters are left out.
public enum LibraryChapter: Hashable, Sendable {
    case pinned, thisWeek
    case month(year: Int, month: Int)
    case year(Int)

    private static let months = [
        "January", "February", "March", "April", "May", "June",
        "July", "August", "September", "October", "November", "December",
    ]

    /// The web's `ChapterKey`: "pinned", "thisWeek", "2027-03" or "2026".
    public var key: String {
        switch self {
        case .pinned: "pinned"
        case .thisWeek: "thisWeek"
        case .month(let year, let month): "\(year)-\(month < 10 ? "0" : "")\(month)"
        case .year(let year): String(year)
        }
    }

    /// "Pinned", "This week", "March" or "2026". In English, as the rest of the app is.
    public var label: String {
        switch self {
        case .pinned: "Pinned"
        case .thisWeek: "This week"
        case .month(_, let month): Self.months[month - 1]
        case .year(let year): String(year)
        }
    }

    /// A month or a year: everything after Pinned and This week. It folds to one line.
    public var isOlder: Bool { self != .pinned && self != .thisWeek }

    /// Its place on the page. A month of this year is newer than every past year.
    private var rank: Int {
        switch self {
        case .pinned: .max
        case .thisWeek: .max - 1
        case .month(let year, let month): year * 100 + month
        case .year(let year): year * 100
        }
    }

    static func newestFirst(_ a: LibraryChapter, _ b: LibraryChapter) -> Bool { a.rank > b.rank }

    /// `getChapterForDate`: This week for today and the seven days before it, then the
    /// month while it is in this year, then the year. Only the calendar's time zone is
    /// read: years and months are Gregorian in every region, as on the web.
    public static func forDate(_ date: Date, now: Date, calendar: Calendar = .current) -> LibraryChapter {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let today = gregorian.startOfDay(for: now)
        let day = gregorian.startOfDay(for: date)
        // The web divides milliseconds by a day and floors; across a clock change that
        // can be a fraction short, which floor turns into one day fewer. Same here.
        let days = Int((today.timeIntervalSince(day) / 86_400).rounded(.down))
        if days < 8 { return .thisWeek }
        let parts = gregorian.dateComponents([.year, .month], from: date)
        let year = parts.year ?? 1970
        if year < gregorian.component(.year, from: now) { return .year(year) }
        return .month(year: year, month: parts.month ?? 1)
    }
}

/// One chapter and its notes, in order.
public struct LibrarySection: Equatable, Sendable, Identifiable {
    public let chapter: LibraryChapter
    public let notes: [LibraryNote]
    public var id: String { chapter.key }

    public init(chapter: LibraryChapter, notes: [LibraryNote]) {
        self.chapter = chapter
        self.notes = notes
    }

    /// The first three titles, for the line of a folded chapter. A locked note has none.
    public var firstTitles: String {
        notes.lazy.compactMap { $0.preview?.title }.prefix(3).joined(separator: ", ")
    }

    /// Groups notes into chapters. Every note lands in exactly one chapter.
    public static func group(_ notes: [LibraryNote], now: Date, calendar: Calendar = .current) -> [LibrarySection] {
        Dictionary(grouping: notes) { note in
            note.pinned ? .pinned : LibraryChapter.forDate(note.chapterDate, now: now, calendar: calendar)
        }
        .sorted { LibraryChapter.newestFirst($0.key, $1.key) }
        .map { LibrarySection(chapter: $0.key, notes: $0.value.sorted(by: LibraryNote.newestEditFirst)) }
    }

    /// `startsOpen`: Pinned and This week always do. Months and years start folded from 20
    /// notes, except that the newest starts open when nothing is over it, so the page never
    /// starts with no notes on it.
    public static func startsOpen(_ chapter: LibraryChapter, first: LibraryChapter?, noteCount: Int) -> Bool {
        !chapter.isOlder || noteCount < 20 || chapter == first
    }
}
