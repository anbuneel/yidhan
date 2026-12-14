import Foundation

// The library's query grammar, ported from `src/utils/searchQuery.ts`. A query splits
// into metadata filters and a free-text remainder. The operators are the ones
// `docs/ui-layout.md` lists ("Search Operators"): `tag:`, `is:pinned`, `before:`,
// `after:`, and quoted phrases. All of them make sense for a read-only library, so all
// are here.
//
// The web reads the query one UTF-16 code unit at a time and tests whitespace with the
// JavaScript `\s` class. This port does the same, so a query splits in the same places.

public struct SearchDateFilter: Equatable, Sendable {
    public enum Precision: Equatable, Sendable { case month, day }
    /// As typed: `2026-03` or `2026-03-15`.
    public let value: String
    public let precision: Precision

    public init(value: String, precision: Precision) {
        self.value = value
        self.precision = precision
    }
}

public struct SearchQueryFilters: Equatable, Sendable {
    /// Lowercased tag names. A note must carry every one.
    public var tags: [String] = []
    /// `true` for `is:pinned`; nil when the query does not say.
    public var pinned: Bool?
    public var before: [SearchDateFilter] = []
    public var after: [SearchDateFilter] = []

    public init(tags: [String] = [], pinned: Bool? = nil, before: [SearchDateFilter] = [], after: [SearchDateFilter] = []) {
        self.tags = tags
        self.pinned = pinned
        self.before = before
        self.after = after
    }
}

public struct SearchTextTerm: Equatable, Sendable {
    public let value: String
    /// `value` lowercased the way JavaScript's `toLowerCase` does it.
    public let normalized: String
    public let quoted: Bool

    public init(value: String, normalized: String, quoted: Bool) {
        self.value = value
        self.normalized = normalized
        self.quoted = quoted
    }
}

public struct ParsedSearchQuery: Equatable, Sendable {
    public let filters: SearchQueryFilters
    public let textTerms: [SearchTextTerm]

    public init(filters: SearchQueryFilters, textTerms: [SearchTextTerm]) {
        self.filters = filters
        self.textTerms = textTerms
    }

    /// Split a library query into metadata filters and free-text terms. An invalid
    /// supported operator is ignored. Unknown text stays in the free-text remainder.
    public static func parse(_ query: String) -> ParsedSearchQuery {
        var filters = SearchQueryFilters()
        var textTerms: [SearchTextTerm] = []

        for token in tokenize(query) {
            if !token.quoted {
                let units = Array(token.value.utf16)
                if let separator = units.firstIndex(of: UTF16Unit.colon) {
                    let op = SearchText.lowercased(String(decoding: units[..<separator], as: UTF16.self))
                    let operand = SearchText.jsTrim(String(decoding: units[(separator + 1)...], as: UTF16.self))

                    switch op {
                    case "tag":
                        // Tag names are 1 to 20 characters (`CLAUDE.md`, import limits),
                        // counted in UTF-16 units as the web counts them.
                        let length = operand.utf16.count
                        if length >= 1 && length <= 20 {
                            filters.tags.append(SearchText.lowercased(operand))
                        }
                        continue
                    case "is":
                        if SearchText.lowercased(operand) == "pinned" { filters.pinned = true }
                        continue
                    case "before":
                        if let date = parseDate(operand) { filters.before.append(date) }
                        continue
                    case "after":
                        if let date = parseDate(operand) { filters.after.append(date) }
                        continue
                    default:
                        break
                    }
                }
            }
            textTerms.append(SearchTextTerm(value: token.value, normalized: SearchText.lowercased(token.value), quoted: token.quoted))
        }
        return ParsedSearchQuery(filters: filters, textTerms: textTerms)
    }

    struct Token: Equatable {
        let value: String
        let quoted: Bool
    }

    /// `tokenizeQuery`: whitespace splits tokens outside quotes; a quote toggles quoting
    /// and is dropped. A token is "quoted" when it starts with a quote.
    static func tokenize(_ query: String) -> [Token] {
        let units = Array(query.utf16)
        var tokens: [Token] = []
        var index = 0
        while index < units.count {
            while index < units.count, SearchText.isJSWhitespace(units[index]) { index += 1 }
            if index >= units.count { break }

            let startsQuoted = units[index] == UTF16Unit.quote
            var value: [UInt16] = []
            var inQuotes = false
            while index < units.count {
                let unit = units[index]
                if unit == UTF16Unit.quote {
                    inQuotes.toggle()
                    index += 1
                    continue
                }
                if !inQuotes && SearchText.isJSWhitespace(unit) { break }
                value.append(unit)
                index += 1
            }
            if !value.isEmpty {
                tokens.append(Token(value: String(decoding: value, as: UTF16.self), quoted: startsQuoted))
            }
        }
        return tokens
    }

    /// `parseDateFilter`: `YYYY-MM` or `YYYY-MM-DD`, ASCII digits, a real calendar date.
    static func parseDate(_ value: String) -> SearchDateFilter? {
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3,
              parts[0].utf8.count == 4, parts[1].utf8.count == 2,
              parts.allSatisfy({ $0.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 } }),
              let year = Int(parts[0]), let month = Int(parts[1]) else { return nil }
        guard (1...12).contains(month) else { return nil }
        if parts.count == 2 { return SearchDateFilter(value: value, precision: .month) }

        guard parts[2].utf8.count == 2, let day = Int(parts[2]) else { return nil }
        guard day >= 1 && day <= daysInMonth(year: year, month: month) else { return nil }
        return SearchDateFilter(value: value, precision: .day)
    }

    /// `new Date(Date.UTC(year, month, 0)).getUTCDate()`. `Date.UTC` reads a year from 0
    /// to 99 as 1900 to 1999, so this does too.
    static func daysInMonth(year: Int, month: Int) -> Int {
        let year = (0...99).contains(year) ? year + 1900 : year
        switch month {
        case 2:
            let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
            return leap ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }
}

extension SearchQueryFilters {
    /// `matchesFilters` in `useNoteSearch.ts`. Dates compare the note's last edit as a
    /// Gregorian date in the reader's time zone; both bounds are inclusive. Pass a
    /// calendar from `gregorian(in:)`.
    func matches(_ note: LibraryNote, calendar: Calendar) -> Bool {
        if !tags.isEmpty {
            let noteTags = Set(note.tags.map { SearchText.lowercased($0.name) })
            guard tags.allSatisfy({ noteTags.contains($0) }) else { return false }
        }
        if let pinned, note.pinned != pinned { return false }
        if !before.isEmpty || !after.isEmpty {
            let date = note.chapterDate
            for filter in before where Self.calendarKey(date, filter.precision, calendar) > filter.value { return false }
            for filter in after where Self.calendarKey(date, filter.precision, calendar) < filter.value { return false }
        }
        return true
    }

    /// A Gregorian calendar in the given calendar's time zone. The query's dates are
    /// Gregorian, as the web's `Date` is, so a phone set to the Buddhist or Japanese
    /// calendar must still compare 2026 with 2026.
    public static func gregorian(in calendar: Calendar) -> Calendar {
        if calendar.identifier == .gregorian { return calendar }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        return gregorian
    }

    /// `calendarKey`: `YYYY-MM` or `YYYY-MM-DD` in the given calendar. Compared as
    /// strings, as on the web; every character is an ASCII digit or a dash.
    static func calendarKey(_ date: Date, _ precision: SearchDateFilter.Precision, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let year = String(format: "%04d", parts.year ?? 0)
        let month = String(format: "%02d", parts.month ?? 0)
        if precision == .month { return "\(year)-\(month)" }
        return "\(year)-\(month)-\(String(format: "%02d", parts.day ?? 0))"
    }
}

enum UTF16Unit {
    static let quote: UInt16 = 0x22
    static let colon: UInt16 = 0x3A
}
