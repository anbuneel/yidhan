import Foundation

// The server side of the sync queue's writes (milestone 168, session 2).
//
// `NoteWriteServer` is the list of PostgREST requests the web's `processNoteOperation`,
// `processTagOperation` and `processNoteTagOperation` make (`src/services/syncEngine.ts`),
// one method each, with the same columns, filters and `.maybeSingle()` behaviour. The
// rules that decide which request to make live in `ServerSyncTransport` (YidhanStore).
// The only real server is `SupabaseNoteWriteServer` (YidhanSupabase); tests use a fake
// PostgREST behind a recording URL session.
//
// Nothing here holds or needs a key. Bodies carry the stored ciphertext as it is.

/// A JSON value in a write body.
public enum WriteValue: Equatable, Sendable {
    case string(String)
    case integer(Int)
    case bool(Bool)
    case null

    var json: Any {
        switch self {
        case .string(let value): return value
        case .integer(let value): return value
        case .bool(let value): return value
        case .null: return NSNull()
        }
    }
}

/// One write body: column name to value. Encoded with sorted keys and unescaped
/// slashes, so the bytes are stable and match `JSON.stringify` for base64 text.
public struct WriteBody: Equatable, Sendable {
    public var fields: [String: WriteValue]

    public init(_ fields: [String: WriteValue]) {
        self.fields = fields
    }

    public subscript(_ key: String) -> WriteValue? {
        get { fields[key] }
        set { fields[key] = newValue }
    }

    public var keys: Set<String> { Set(fields.keys) }

    public func jsonData() -> Data {
        let object = fields.mapValues(\.json)
        // Strings, integers, booleans and null only: serialization cannot fail.
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
    }
}

/// What create's existence check reads: `select('id, updated_at, content_hash')`.
public struct ServerNoteStamp: Decodable, Equatable, Sendable {
    public var id: String
    /// The server's raw string, as sent.
    public var updatedAt: String
    public var contentHash: String?

    public init(id: String, updatedAt: String, contentHash: String?) {
        self.id = id
        self.updatedAt = updatedAt
        self.contentHash = contentHash
    }

    enum CodingKeys: String, CodingKey {
        case id
        case updatedAt = "updated_at"
        case contentHash = "content_hash"
    }
}

/// A `tags` row as a write reads or returns it.
public struct ServerTagVersion: Decodable, Equatable, Sendable {
    public var id: String
    public var name: String?
    public var color: String?
    public var createdAt: String?
    public var updatedAt: String?

    public init(id: String, name: String? = nil, color: String? = nil, createdAt: String? = nil, updatedAt: String? = nil) {
        self.id = id
        self.name = name
        self.color = color
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, name, color
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    /// The web's tag timestamp: `updated_at` when the row has it, else `created_at`.
    public var serverTime: String? { updatedAt ?? createdAt }
}

/// The requests a sync write makes. Every method throws `SyncFailure`, mapped from the
/// HTTP status and the Postgres or PostgREST code only. A refusal that is not the
/// server's answer (another account signed in, the session ended, editing not allowed)
/// is a `SyncFailure` with `isCancellation` set: nothing was sent, and the entry stays
/// as it was.
///
/// `.maybeSingle()` methods return nil for zero rows. More than one row is a failure.
public protocol NoteWriteServer: Sendable {
    /// The user every request is sent as. A stored session for anyone else is refused
    /// before a request goes out.
    var userId: LowercaseUUID { get }

    /// `from('notes').select('id, updated_at, content_hash').eq('id', id).maybeSingle()`
    func noteStamp(id: String) async throws -> ServerNoteStamp?
    /// `from('notes').select('updated_at').eq('id', id).maybeSingle()`
    func noteUpdatedAt(id: String) async throws -> String?
    /// `from('notes').select('*').eq('id', id).maybeSingle()`
    func note(id: String) async throws -> ServerNoteRow?
    /// `from('notes').insert(body).select().maybeSingle()`
    func insertNote(_ body: WriteBody) async throws -> ServerNoteRow?
    /// `from('notes').insert(body).select('updated_at').maybeSingle()`, the rebuild.
    func insertRebuiltNote(_ body: WriteBody) async throws -> String?
    /// `from('notes').update(body).eq('id', id)[.eq('updated_at', raw)].select().maybeSingle()`
    func updateNote(id: String, _ body: WriteBody, matchingUpdatedAt: String?) async throws -> ServerNoteRow?
    /// `from('notes').update(body).eq('id', id).select(columns).maybeSingle()`, for
    /// soft delete (`updated_at`), restore and pin (`*`). Returns the row's `updated_at`.
    func patchNote(id: String, _ body: WriteBody, select columns: String) async throws -> String?
    /// `from('notes').delete().eq('id', id)`. A missing row is success.
    func deleteNote(id: String) async throws

    /// `from('tags').select('id, created_at, updated_at').eq('id', id).maybeSingle()`
    func tagStamp(id: String) async throws -> ServerTagVersion?
    /// `from('tags').select('*').eq('name', name).maybeSingle()`. iOS only: the name
    /// clash repair. Row-level security scopes it to the user.
    func tag(named name: String) async throws -> ServerTagVersion?
    /// `from('tags').insert(body).select().maybeSingle()`
    func insertTag(_ body: WriteBody) async throws -> ServerTagVersion?
    /// `from('tags').update(body).eq('id', id).select().maybeSingle()`
    func updateTag(id: String, _ body: WriteBody) async throws -> ServerTagVersion?
    /// `from('tags').delete().eq('id', id)`
    func deleteTag(id: String) async throws

    /// `from('note_tags').insert({ note_id, tag_id })`, no row returned.
    func insertNoteTag(noteId: String, tagId: String) async throws
    /// `from('note_tags').delete().eq('note_id', noteId).eq('tag_id', tagId)`
    func deleteNoteTag(noteId: String, tagId: String) async throws
}

extension SyncFailure {
    /// The signed-in account is not the one this server writes as. Nothing was sent.
    public static let accountChanged = SyncFailure(isCancellation: true, message: "The signed-in account changed")
    /// No session, or the server refused it even after one refresh. Nothing more is sent.
    public static let sessionEnded = SyncFailure(isCancellation: true, message: "The session ended")
    /// `EditingPermission` does not allow this user to write. Nothing was sent.
    public static let writesNotAllowed = SyncFailure(isCancellation: true, message: "Writes are not allowed for this account")

    /// A failure that will not clear on its own: a malformed or unsupported row, a
    /// plaintext server row. The entry blocks, so it stays visible.
    public static func refused(_ message: String) -> SyncFailure {
        SyncFailure(message: message)
    }
}

/// A server timestamp: the raw string the server sent, and the milliseconds it means.
///
/// The raw string is what an update filters on. Parsing it to a `Date` drops Postgres
/// microseconds, and the filter would never match. The milliseconds are for the local
/// `lastSyncedAt` and `serverUpdatedAt` columns only, as `new Date(updated_at)` gives
/// them on the web.
public struct ServerStamp: Equatable, Sendable {
    public let raw: String
    public let milliseconds: Int64

    /// Nil when `raw` is not an ISO 8601 or Postgres timestamp with a zone.
    public init?(_ raw: String) {
        guard let milliseconds = ServerTimestamp.milliseconds(raw) else { return nil }
        self.raw = raw
        self.milliseconds = milliseconds
    }
}

/// Timestamp text, both ways.
public enum ServerTimestamp {
    /// Milliseconds since 1970 for `YYYY-MM-DD[T ]HH:MM[:SS[.fraction]](Z|±HH[:MM]|±HHMM)`.
    /// The fraction is cut to milliseconds, as JavaScript's `Date` does. Nil for anything
    /// else, a timestamp with no zone included.
    public static func milliseconds(_ text: String) -> Int64? {
        let s = Array(text.utf8)
        var i = 0
        func digits(_ count: Int) -> Int? {
            guard i + count <= s.count else { return nil }
            var value = 0
            for k in 0..<count {
                let c = s[i + k]
                guard c >= 48, c <= 57 else { return nil }
                value = value * 10 + Int(c - 48)
            }
            i += count
            return value
        }
        func expect(_ byte: UInt8) -> Bool {
            guard i < s.count, s[i] == byte else { return false }
            i += 1
            return true
        }
        guard let year = digits(4), expect(45), let month = digits(2), expect(45), let day = digits(2) else { return nil }
        guard i < s.count, s[i] == 84 || s[i] == 32 else { return nil }
        i += 1
        guard let hour = digits(2), expect(58), let minute = digits(2) else { return nil }
        var second = 0
        var millis = 0
        if expect(58) {
            guard let value = digits(2) else { return nil }
            second = value
            if expect(46) {
                var count = 0
                while i < s.count, s[i] >= 48, s[i] <= 57 {
                    if count < 3 { millis = millis * 10 + Int(s[i] - 48) }
                    count += 1
                    i += 1
                }
                guard count > 0 else { return nil }
                if count < 3 {
                    for _ in count..<3 { millis *= 10 }
                }
            }
        }
        var offsetMinutes = 0
        guard i < s.count else { return nil }
        if s[i] == 90 {
            i += 1
        } else if s[i] == 43 || s[i] == 45 {
            let sign = s[i] == 45 ? -1 : 1
            i += 1
            guard let offsetHours = digits(2) else { return nil }
            var offsetMins = 0
            if expect(58) {
                guard let value = digits(2) else { return nil }
                offsetMins = value
            } else if i < s.count {
                guard let value = digits(2) else { return nil }
                offsetMins = value
            }
            offsetMinutes = sign * (offsetHours * 60 + offsetMins)
        } else {
            return nil
        }
        guard i == s.count else { return nil }
        guard (1...12).contains(month), (1...31).contains(day), hour <= 23, minute <= 59, second <= 60 else { return nil }

        let days = daysFromCivil(year: year, month: month, day: day)
        let seconds = Int64(days) * 86_400 + Int64(hour * 3600 + minute * 60 + second) - Int64(offsetMinutes * 60)
        return seconds * 1000 + Int64(millis)
    }

    /// `new Date(milliseconds).toISOString()`: UTC, three fraction digits, `Z`.
    public static func isoString(milliseconds: Int64) -> String {
        let seconds = Int64((Double(milliseconds) / 1000).rounded(.down))
        let millis = Int(milliseconds - seconds * 1000)
        let days = Int((Double(seconds) / 86_400).rounded(.down))
        let secondOfDay = Int(seconds - Int64(days) * 86_400)
        let (year, month, day) = civilFromDays(days)
        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ",
            year, month, day, secondOfDay / 3600, (secondOfDay % 3600) / 60, secondOfDay % 60, millis
        )
    }

    // Howard Hinnant's civil calendar algorithms, proleptic Gregorian.
    private static func daysFromCivil(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (month + 9) % 12
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    private static func civilFromDays(_ days: Int) -> (Int, Int, Int) {
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = doy - (153 * mp + 2) / 5 + 1
        let month = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (month <= 2 ? 1 : 0), month, day)
    }
}

/// The colour keys a tag may carry (`TAG_COLORS` in `src/types.ts`). The UI no longer
/// shows colours, but stored tags and backups keep them.
public enum TagColor {
    public static let keys: Set<String> = ["terracotta", "gold", "forest", "stone", "indigo", "clay", "sage", "plum"]
}

extension ServerNoteRow {
    /// `isLaunchEncryptedDbNote`: empty plaintext columns and every encryption field
    /// present. A row that fails this is plaintext and fails the write closed.
    public var isLaunchEncrypted: Bool {
        (title ?? "").isEmpty && (content ?? "").isEmpty
            && !(encryptedPayload ?? "").isEmpty && !(encryptionIv ?? "").isEmpty
            && encryptionVersion != nil && !(contentHash ?? "").isEmpty
    }
}
