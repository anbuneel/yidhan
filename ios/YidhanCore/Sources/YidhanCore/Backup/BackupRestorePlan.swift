import Foundation

/// What a restore will write, read from a backup's decrypted payload by the web
/// importer's rules (`parseImportedJSON` in `src/utils/exportImport.ts`, `importFile` in
/// `src/utils/importFile.ts`, `createEncryptedNotesBatch` in
/// `src/services/encryptedNotes.ts`).
///
/// - Version 1 or 2, a `notes` array of at most 1,000, each note an object with a string
///   `title` and a string `content`. Anything else refuses the whole file, with the web's
///   words.
/// - A title is cut to 500 UTF-16 units, then trimmed; over 200 refuses the file
///   (`validateNoteTitle`). It stays plain text: never parsed, never sanitized.
/// - A body is sanitized (`ImportSanitizer`), its length checked against 500,000 units,
///   then sanitized again, as the web does.
/// - `tags` is optional. Each tag needs a name that is not blank; it is trimmed and cut
///   to 20 units. A colour the web does not know becomes `stone`.
/// - A note's tags are its strings, cut to 20 units, not trimmed. A note tag links only
///   when it is exactly one of the file's tag names after those cuts, as `importFile`
///   looks it up. Others are dropped without a word, as on the web.
/// - `pinned` is true only for JSON `true`.
/// - Dates: an ISO 8601 date the web reads; anything else, and any date after `now`,
///   becomes `now`. `updatedAt` is never before `createdAt`.
///
/// The web refuses some files only partway through writing (a long title, two tags
/// whose names differ only in case), leaving the notes before it written. Here every
/// check runs before anything is written, and a refusal writes nothing.
public struct BackupRestorePlan: Equatable, Sendable {
    public struct Note: Equatable, Sendable {
        /// Trimmed, at most 200 UTF-16 units.
        public let title: String
        /// Sanitized.
        public let content: String
        /// The keys of the file's tags this note links to, in the note's order.
        public let tagKeys: [String]
        public let pinned: Bool
        public let createdAt: Date
        public let updatedAt: Date
    }

    public struct Tag: Equatable, Sendable {
        /// The name the file's notes look it up by: trimmed, cut to 20 units.
        public let key: String
        /// The name a new tag is stored with: the key, trimmed again (`createTagOffline`).
        public let name: String
        public let color: String
    }

    public let version: Int
    public let notes: [Note]
    public let tags: [Tag]

    /// Why a file is refused. Nothing is written for any of them.
    public enum Refusal: Error, Equatable, Sendable {
        /// `parseImportedJSON` threw a `ValidationError` with this message.
        case invalid(String)
        /// The web would throw this while writing: a title or body too long, or two tags
        /// that are one tag to the web.
        case cannotWrite(String)

        public var message: String {
            switch self {
            case .invalid(let reason), .cannotWrite(let reason): reason
            }
        }
    }

    public static let maxNotes = 1000
    static let maxTitleSlice = 500
    static let maxTagNameLength = 20
    static let defaultTagColor = "stone"

    /// Reads `payload`. Off the main thread: a large file takes a while to sanitize.
    /// Checks `isCancelled` between notes and throws `CancellationError` when it is true.
    public static func read(payload: Data, now: Date, isCancelled: () -> Bool = { Task.isCancelled }) throws -> BackupRestorePlan {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: replacingLoneSurrogateEscapes(payload), options: [.fragmentsAllowed])
        } catch {
            throw Refusal.invalid("Invalid JSON format")
        }
        // `typeof data === 'object'`: an array passes here and fails on its version.
        let root: [String: Any]
        if let dictionary = object as? [String: Any] {
            root = dictionary
        } else if object is [Any] {
            root = [:]
        } else {
            throw Refusal.invalid("Invalid export format: expected an object")
        }

        guard let version = jsonInteger(root["version"]), version == 1 || version == 2 else {
            throw Refusal.invalid("Invalid or unsupported export version")
        }
        guard let rawNotes = root["notes"] as? [Any] else {
            throw Refusal.invalid("Invalid export format: notes must be an array")
        }
        guard rawNotes.count <= maxNotes else {
            throw Refusal.invalid("Too many notes: maximum \(maxNotes) allowed")
        }

        let nowMs = milliseconds(now)
        var parsed: [(title: String, content: String, tags: [String], pinned: Bool, created: Int64, updated: Int64)] = []
        parsed.reserveCapacity(rawNotes.count)
        for (index, raw) in rawNotes.enumerated() {
            // `typeof note === 'object'`: an array is an object with no title.
            let fields: [String: Any]
            if let dictionary = raw as? [String: Any] {
                fields = dictionary
            } else if raw is [Any] {
                fields = [:]
            } else {
                throw Refusal.invalid("Note at index \(index) is invalid")
            }
            guard let title = jsonString(fields["title"]) else {
                throw Refusal.invalid("Note at index \(index) has invalid title")
            }
            guard let content = jsonString(fields["content"]) else {
                throw Refusal.invalid("Note at index \(index) has invalid content")
            }
            let tags = (fields["tags"] as? [Any])?.compactMap(jsonString).map { utf16Prefix($0, maxTagNameLength) } ?? []
            let created = importedDate(fields["createdAt"], nowMs: nowMs)
            let updated = max(created, importedDate(fields["updatedAt"], nowMs: nowMs))
            parsed.append((utf16Prefix(title, maxTitleSlice), content, tags, isJSONTrue(fields["pinned"]), created, updated))
        }

        var tags: [Tag] = []
        if let rawTags = root["tags"] as? [Any] {
            for (index, raw) in rawTags.enumerated() {
                guard let fields = raw as? [String: Any] else {
                    // An array is an object with no name.
                    if raw is [Any] { throw Refusal.invalid("Tag at index \(index) has invalid name") }
                    throw Refusal.invalid("Tag at index \(index) is invalid")
                }
                guard let name = jsonString(fields["name"]), !NoteValidation.ecmaScriptTrim(name).isEmpty else {
                    throw Refusal.invalid("Tag at index \(index) has invalid name")
                }
                let key = utf16Prefix(NoteValidation.ecmaScriptTrim(name), maxTagNameLength)
                let color = jsonString(fields["color"]).flatMap { TagColor.keys.contains($0) ? $0 : nil } ?? defaultTagColor
                tags.append(Tag(key: key, name: NoteValidation.ecmaScriptTrim(key), color: color))
            }
        }

        // Whether the tags can be written depends on the account's tags: see
        // `resolveTags`, run at review and again in the write.
        let keys = Set(tags.map { Array($0.key.utf16) })
        var notes: [Note] = []
        notes.reserveCapacity(parsed.count)
        for entry in parsed {
            if isCancelled() { throw CancellationError() }
            let once = try sanitize(entry.content)
            let title: String
            do {
                title = try NoteValidation.validatedTitle(entry.title)
                try NoteValidation.validateContentLength(once)
            } catch .titleTooLong {
                throw Refusal.cannotWrite(NoteTitleRule.tooLongMessage)
            } catch {
                throw Refusal.cannotWrite("Content must be less than \(NoteValidation.maxContentUTF16Count) characters")
            }
            notes.append(Note(
                title: title,
                content: try sanitize(once),
                // A JS `Map` lookup: code units, not canonical equivalence.
                tagKeys: entry.tags.filter { keys.contains(Array($0.utf16)) },
                pinned: entry.pinned,
                createdAt: date(entry.created),
                updatedAt: date(entry.updated)
            ))
        }
        return BackupRestorePlan(version: version, notes: notes, tags: tags)
    }

    /// Which account tag each of the file's tags becomes, as `importFile` decides: a tag
    /// whose key matches one of `existingNames`, ignoring case, is that tag (its index);
    /// any other is created (nil). `createTagOffline` refuses a name that the account or
    /// an earlier created tag already has, ignoring case, and the web's import stops
    /// there; this throws that refusal instead, before anything is written. Strings are
    /// compared by UTF-16 code units, as JS compares them.
    public static func resolveTags(_ tags: [Tag], existingNames: [String]) throws -> [Int?] {
        let existing = existingNames.map(lowerUnits)
        var taken = existing
        var result: [Int?] = []
        result.reserveCapacity(tags.count)
        for tag in tags {
            if let match = existing.firstIndex(of: lowerUnits(tag.key)) {
                result.append(match)
                continue
            }
            let name = lowerUnits(tag.name)
            guard !taken.contains(name) else { throw Refusal.cannotWrite("A tag with this name already exists") }
            taken.append(name)
            result.append(nil)
        }
        return result
    }

    private static func lowerUnits(_ text: String) -> [UInt16] {
        Array(text.lowercased().utf16)
    }

    /// `JSON.parse` takes a lone surrogate escape (`"\ud83c"`), and the web can write one:
    /// its import cuts a tag name at 20 UTF-16 units, which can split an emoji, and its
    /// export escapes the half. `JSONSerialization` refuses the whole file for it. Each
    /// lone one becomes U+FFFD, as a Swift `String` would hold it anyway.
    static func replacingLoneSurrogateEscapes(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        let backslash = UInt8(ascii: "\\"), u = UInt8(ascii: "u")
        func unit(at index: Int) -> UInt16? {
            guard index + 6 <= bytes.count, bytes[index] == backslash, bytes[index + 1] == u else { return nil }
            var value: UInt16 = 0
            for byte in bytes[(index + 2)..<(index + 6)] {
                guard let digit = UInt16(String(UnicodeScalar(byte)), radix: 16) else { return nil }
                value = value << 4 | digit
            }
            return value
        }
        guard bytes.contains(backslash) else { return data }
        let replacement = Array("\\ufffd".utf8)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var changed = false
        var index = 0
        while index < bytes.count {
            guard bytes[index] == backslash, index + 1 < bytes.count else {
                out.append(bytes[index])
                index += 1
                continue
            }
            guard let value = unit(at: index) else {
                // Any other escape, `\\` included: copied whole, so its second byte is
                // never read as the start of another.
                out.append(contentsOf: bytes[index..<(index + 2)])
                index += 2
                continue
            }
            if (0xD800...0xDBFF).contains(value), let next = unit(at: index + 6), (0xDC00...0xDFFF).contains(next) {
                out.append(contentsOf: bytes[index..<(index + 12)])
                index += 12
            } else if (0xD800...0xDFFF).contains(value) {
                out.append(contentsOf: replacement)
                changed = true
                index += 6
            } else {
                out.append(contentsOf: bytes[index..<(index + 6)])
                index += 6
            }
        }
        return changed ? Data(out) : data
    }

    private static func sanitize(_ html: String) throws -> String {
        do {
            return try ImportSanitizer.sanitize(html)
        } catch {
            // The parser itself failed. The web's DOMParser never does; refuse the file
            // rather than store something unsanitized.
            throw Refusal.cannotWrite("A note's text could not be read")
        }
    }

    // MARK: JSON values as JavaScript sees them

    /// A JSON string. `JSONSerialization` never gives an `NSString` for anything else.
    static func jsonString(_ value: Any?) -> String? {
        value as? String
    }

    /// `d.version === 1` or `=== 2`: a JSON number, not a boolean, not a string.
    static func jsonInteger(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double.isFinite, double == double.rounded(.towardZero), abs(double) < 1e15 else { return nil }
        return Int(double)
    }

    /// `n.pinned === true`.
    static func isJSONTrue(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return false }
        return number.boolValue
    }

    /// `value.slice(0, count)`, counting UTF-16 units. A cut through a surrogate pair
    /// leaves U+FFFD where JavaScript would leave half the pair.
    static func utf16Prefix(_ value: String, _ count: Int) -> String {
        guard value.utf16.count > count else { return value }
        return String(decoding: Array(value.utf16.prefix(count)), as: UTF16.self)
    }

    // MARK: Dates

    /// `sanitizeImportedDate`: a date string the web reads, never after now; else now.
    static func importedDate(_ value: Any?, nowMs: Int64) -> Int64 {
        guard let text = value as? String, let parsed = JSDateParser.parse(text) else { return nowMs }
        return min(parsed, nowMs)
    }

    static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded(.down))
    }

    static func date(_ milliseconds: Int64) -> Date {
        Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000)
    }
}

/// `new Date(string)` for the ECMAScript date time string format: `YYYY`, `YYYY-MM` or
/// `YYYY-MM-DD` (also `±YYYYYY`), optionally `THH:mm`, `:ss` and a fraction, then `Z` or
/// `±HH:mm`. A date alone is UTC; a date and time with no offset is local time, as
/// JavaScript reads it. Every date the web writes is `toISOString()`, which this reads
/// exactly. Other forms V8 also guesses at (`March 7, 2026`) read as invalid here, so
/// the restore gives them the current time.
public enum JSDateParser {
    public static func parse(_ text: String, timeZone: TimeZone = .current) -> Int64? {
        var scanner = Array(text.utf8)[...]

        func digits(_ count: Int) -> Int? {
            guard scanner.count >= count else { return nil }
            var value = 0
            for byte in scanner.prefix(count) {
                guard (0x30...0x39).contains(byte) else { return nil }
                value = value * 10 + Int(byte - 0x30)
            }
            scanner = scanner.dropFirst(count)
            return value
        }
        func take(_ byte: UInt8) -> Bool {
            guard scanner.first == byte else { return false }
            scanner = scanner.dropFirst()
            return true
        }

        // Year.
        var year: Int
        if scanner.first == 0x2B || scanner.first == 0x2D {
            let negative = scanner.first == 0x2D
            scanner = scanner.dropFirst()
            guard let value = digits(6) else { return nil }
            if negative && value == 0 { return nil }
            year = negative ? -value : value
        } else {
            guard let value = digits(4) else { return nil }
            year = value
        }
        var month = 1
        var day = 1
        if take(0x2D) {
            guard let value = digits(2) else { return nil }
            month = value
            if take(0x2D) {
                guard let value = digits(2) else { return nil }
                day = value
            }
        }
        guard (1...12).contains(month), day >= 1, day <= daysIn(month: month, year: year) else { return nil }

        var hour = 0, minute = 0, second = 0, milli = 0
        var hasTime = false
        var offsetMinutes: Int?
        if take(0x54) {
            hasTime = true
            guard let h = digits(2), take(0x3A), let m = digits(2) else { return nil }
            hour = h
            minute = m
            if take(0x3A) {
                guard let s = digits(2) else { return nil }
                second = s
                if take(0x2E) {
                    var count = 0
                    while let byte = scanner.first, (0x30...0x39).contains(byte) {
                        if count < 3 { milli = milli * 10 + Int(byte - 0x30) }
                        count += 1
                        scanner = scanner.dropFirst()
                    }
                    guard count > 0 else { return nil }
                    for _ in count..<max(count, 3) { milli *= 10 }
                }
            }
            if take(0x5A) {
                offsetMinutes = 0
            } else if scanner.first == 0x2B || scanner.first == 0x2D {
                let sign = scanner.first == 0x2D ? -1 : 1
                scanner = scanner.dropFirst()
                guard let oh = digits(2), take(0x3A), let om = digits(2), oh <= 23, om <= 59 else { return nil }
                offsetMinutes = sign * (oh * 60 + om)
            }
        } else if take(0x5A) {
            offsetMinutes = 0
        }
        guard scanner.isEmpty else { return nil }
        guard minute <= 59, second <= 59 else { return nil }
        guard hour <= 23 || (hour == 24 && minute == 0 && second == 0 && milli == 0) else { return nil }

        let days = daysFromCivil(year: year, month: month, day: day)
        var ms = (Int64(days) * 86_400 + Int64(hour) * 3600 + Int64(minute) * 60 + Int64(second)) * 1000 + Int64(milli)
        if let offsetMinutes {
            ms -= Int64(offsetMinutes) * 60_000
        } else if hasTime {
            // Local time: the zone's offset at that wall-clock time.
            let guess = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
            let offset = timeZone.secondsFromGMT(for: guess.addingTimeInterval(-TimeInterval(timeZone.secondsFromGMT(for: guess))))
            ms -= Int64(offset) * 1000
        }
        // ECMAScript's time value range.
        guard abs(ms) <= 8_640_000_000_000_000 else { return nil }
        return ms
    }

    static func daysIn(month: Int, year: Int) -> Int {
        switch month {
        case 2: return (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    /// Days since 1970-01-01 (Howard Hinnant's `days_from_civil`).
    static func daysFromCivil(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (month + 9) % 12
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }
}
