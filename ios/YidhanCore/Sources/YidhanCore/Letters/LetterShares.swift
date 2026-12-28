import Foundation

// "Share as Letter" on the server (172-3): the `note_shares` row, its expiry, and the
// gateway protocol the app's Supabase code implements. The crypto and the link are in
// `Letter.swift` (165-3).
//
// Table rules (`createNoteShare` and `revokeNoteShare` in `src/services/notes.ts`):
// - One row per note, revoked and expired rows included (`unique(note_id)`).
// - Sharing a note that has a row updates it: new token, new ciphertext, new expiry,
//   `revoked_at: null`. The old link stops opening, because `fetch_shared_note` looks
//   up the token.
// - Revoking sets `revoked_at`. The row stays.
// - Changing a live letter's expiry sets `expires_at` only (`updateNoteShareExpiration`).
//   The token, ciphertext and key stay, so the link is the same. The update policy
//   does not refuse an expired row, so the request filters it out itself.
// - The IV column is `iv`. Expiry is 1, 7 or 30 days from the device's clock, capped at
//   30 days from the server's clock by a trigger that answers `23514`.
// - The insert names no user. The column defaults to `auth.uid()`
//   (`default_user_id_to_auth_uid.sql`), so the session's token names the user.

/// How long a letter lasts: 1, 7 or 30 days, as the web offers. No other value can be
/// built, so no other value can be sent.
public enum LetterExpiry: Int, CaseIterable, Sendable {
    case oneDay = 1
    case sevenDays = 7
    case thirtyDays = 30

    /// The web's default.
    public static let standard = LetterExpiry.sevenDays

    /// Nil for anything but 1, 7 or 30: 0, 2, 31 and negative days included.
    public init?(days: Int) {
        self.init(rawValue: days)
    }

    public var days: Int { rawValue }

    /// `computeExpiresAt`: now plus whole days, as an ISO 8601 string.
    public func expiresAt(from now: Date) -> String {
        VaultTime.isoString(now.addingTimeInterval(TimeInterval(days) * 86_400))
    }

    /// The choice the web selects when it reopens on a live letter: the smallest option
    /// that covers the days left (`ShareModal`, `daysRemaining`).
    public static func covering(_ ends: Date, now: Date) -> LetterExpiry {
        let daysLeft = (ends.timeIntervalSince(now) / 86_400).rounded(.up)
        if daysLeft <= 1 { return .oneDay }
        if daysLeft <= 7 { return .sevenDays }
        return .thirtyDays
    }
}

/// A `note_shares` row as the owner reads it. The token is a capability credential:
/// it is never logged, and no error or message carries it.
public struct LetterRow: Equatable, Sendable, Decodable {
    public let id: String
    public let noteId: String
    public let token: String
    public let expiresAt: String
    public let revokedAt: String?
    public let encryptedPayload: String
    public let iv: String
    public let encryptionVersion: Int

    public init(id: String, noteId: String, token: String, expiresAt: String, revokedAt: String?, encryptedPayload: String, iv: String, encryptionVersion: Int) {
        self.id = id
        self.noteId = noteId
        self.token = token
        self.expiresAt = expiresAt
        self.revokedAt = revokedAt
        self.encryptedPayload = encryptedPayload
        self.iv = iv
        self.encryptionVersion = encryptionVersion
    }

    enum CodingKeys: String, CodingKey {
        case id
        case noteId = "note_id"
        case token = "share_token"
        case expiresAt = "expires_at"
        case revokedAt = "revoked_at"
        case encryptedPayload = "encrypted_payload"
        case iv
        case encryptionVersion = "encryption_version"
    }

    /// The letter's state, from this row alone.
    public func state(now: Date) -> LetterState {
        if revokedAt != nil { return .revoked }
        guard let ms = ServerTimestamp.milliseconds(expiresAt) else { return .expired(nil) }
        let ends = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
        return ends > now ? .live(ends: ends) : .expired(ends)
    }

    /// Whether `other` is the same letter as this row: the same row, token and
    /// ciphertext. The expiry may differ.
    public func isSameLetter(as other: LetterRow) -> Bool {
        id == other.id && noteId == other.noteId && token == other.token
            && encryptedPayload == other.encryptedPayload && iv == other.iv
            && encryptionVersion == other.encryptionVersion
    }

    /// Whether this row holds exactly `letter`'s token and ciphertext, unrevoked.
    func holds(_ write: LetterWrite, noteId wanted: LowercaseUUID) -> Bool {
        noteId == wanted.value
            && token == write.token.value
            && encryptedPayload == write.encrypted.ciphertext
            && iv == write.encrypted.iv
            && encryptionVersion == write.encrypted.version
            && revokedAt == nil
    }
}

/// What the note screen says about a note's letter.
public enum LetterState: Equatable, Sendable {
    /// The note has never been shared.
    case none
    /// The link opens until `ends`.
    case live(ends: Date)
    /// Sharing was stopped.
    case revoked
    /// The link stopped working at this time. Nil when the stored time does not read.
    case expired(Date?)

    public init(row: LetterRow?, now: Date) {
        self = row?.state(now: now) ?? .none
    }

    public var isLive: Bool {
        if case .live = self { return true }
        return false
    }
}

/// The columns a share write sets. The key is not here: it never leaves the phone.
public struct LetterWrite: Sendable {
    public let token: LetterToken
    public let encrypted: EncryptedLetter
    /// ISO 8601, from `LetterExpiry.expiresAt`.
    public let expiresAt: String

    public init(token: LetterToken, encrypted: EncryptedLetter, expiresAt: String) {
        self.token = token
        self.encrypted = encrypted
        self.expiresAt = expiresAt
    }
}

/// A new expiry for a live letter (`updateNoteShareExpiration` on the web). Built only
/// from a `LetterExpiry`, so only 1, 7 or 30 days can be sent.
public struct LetterExpiryChange: Equatable, Sendable {
    /// ISO 8601: `now` plus the chosen days, from the phone's clock, as the web does.
    public let expiresAt: String
    /// ISO 8601: `now`. The row changes only while it expires after this time.
    public let liveAfter: String

    public init(_ expiry: LetterExpiry, now: Date) {
        expiresAt = expiry.expiresAt(from: now)
        liveAfter = VaultTime.isoString(now)
    }
}

/// Why a letter request failed. No case carries the server's text, the token or the
/// key.
public enum LetterFailure: Error, Equatable, Sendable {
    /// The request did not reach the server, or its reply was lost. A write may have
    /// landed.
    case offline
    /// The session ended or belongs to another account.
    case sessionEnded
    /// This account may not write (`EditingPermission`). Nothing was sent.
    case notAllowed
    /// `23505`: a row for this note already exists.
    case alreadyExists
    /// A replace matched no row: the row no longer holds the token this sheet read.
    case rowChanged
    /// `23514`: the expiry is more than 30 days ahead of the server's clock, or missing.
    case expiryTooLong
    /// The server refused the request.
    case server
    /// The server, or a gateway in front of it, is in trouble (408, 425, 429 or 5xx). A
    /// write may have landed.
    case unclear
    /// The server answered with something this build does not read. A write may have
    /// landed.
    case unreadable
    /// The request was cancelled.
    case cancelled

    /// After this answer to a write, the letter may be stored all the same.
    var mayHaveLanded: Bool {
        switch self {
        case .offline, .cancelled, .unclear, .unreadable: true
        case .sessionEnded, .notAllowed, .alreadyExists, .rowChanged, .expiryTooLong, .server: false
        }
    }
}

/// The `note_shares` requests the web sends, for one user. `SupabaseLetterServer`
/// implements it; tests use a fake server behind it.
public protocol LetterServer: Sendable {
    var userId: LowercaseUUID { get }
    /// The note's row, revoked and expired included. Nil when there is none.
    func letter(noteId: LowercaseUUID) async throws -> LetterRow?
    /// A new row. Throws `alreadyExists` when another device inserted first.
    func insertLetter(noteId: LowercaseUUID, _ write: LetterWrite) async throws -> LetterRow
    /// Replaces the row with `id` while it still holds `token`: new token, ciphertext and
    /// expiry, `revoked_at: null`. Throws `rowChanged` when the row holds another token.
    func replaceLetter(id: String, token: String, _ write: LetterWrite) async throws -> LetterRow
    /// Sets `revoked_at` on the note's row while it holds `token` and is not revoked.
    func revokeLetter(noteId: LowercaseUUID, token: String, at time: String) async throws
    /// Sets `expires_at`, and nothing else, on the note's row while it holds `token`, is
    /// not revoked and has not expired. Returns the row as stored. Throws `rowChanged`
    /// when no row matches.
    func changeLetterExpiry(noteId: LowercaseUUID, token: String, _ change: LetterExpiryChange) async throws -> LetterRow
}

/// What a letter is made from: the note as saved and confirmed by the server.
public struct LetterSource: Sendable, Equatable {
    public let noteId: LowercaseUUID
    public let title: String
    /// The stored HTML, as the editor saved it. Nothing is added or rewritten.
    public let content: String
    public let tags: [LetterTag]
    /// The content hash of the saved version. A pending letter is reused only for the
    /// same version.
    public let contentHash: String

    public init(noteId: LowercaseUUID, title: String, content: String, tags: [LetterTag], contentHash: String) {
        self.noteId = noteId
        self.title = title
        self.content = content
        self.tags = tags
        self.contentHash = contentHash
    }
}

/// Why a new letter may not be made now. No write is sent for any of these. Only
/// `blocksReading` ones also stop the sheet from reading the row and stopping a letter.
public enum LetterRefusal: Equatable, Sendable {
    /// The note is gone.
    case missing
    /// The note is in the trash.
    case trashed
    /// The note, or one of its tags, has changes the server has not confirmed.
    case notSynced
    /// The open editor holds words that are not saved: a save failed or has not run.
    /// The stored version is not what the screen shows, so it is not shared.
    case unsavedWords
    /// The stored version is not the one the screen shows: another device's copy
    /// arrived and the editor did not take it.
    case notOnScreen
    /// The note has two versions.
    case conflict
    /// The note does not open with this key.
    case locked
    /// The note belongs to another account.
    case otherUser
    /// The vault is locked or the sync session closed.
    case closed
    /// This build is below `schema_version.min_ios_version`. New letters are blocked;
    /// reading an existing share and stopping it remain allowed.
    case clientOutdated

    /// Whether the sheet may not even read the row or stop a letter. Reading and
    /// stopping need no note content: only an open session, a held key and a note
    /// that is this user's.
    public var blocksReading: Bool {
        switch self {
        case .missing, .otherUser, .closed: true
        case .trashed, .notSynced, .unsavedWords, .notOnScreen, .conflict, .locked, .clientOutdated: false
        }
    }
}

public enum LetterSourceRead: Equatable, Sendable {
    case ready(LetterSource)
    case refused(LetterRefusal)

    public var refusal: LetterRefusal? {
        if case .refused(let refusal) = self { return refusal }
        return nil
    }
}

/// The site a letter opens on, from the `YIDHAN_LETTER_HOST` build setting. A custom
/// domain is a change to that setting, not to code.
public struct LetterOrigin: Sendable, Equatable {
    public static let hostKey = "YidhanLetterHost"

    /// `https://<host>`, with no slash at the end.
    public let value: String

    /// Nil unless `host` is a bare host name: letters, digits, dots and hyphens.
    public init?(host: String?) {
        let host = (host ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, !host.contains("$("), host.contains("."), !host.hasPrefix("."), !host.hasSuffix(".") else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
        guard host.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        value = "https://\(host.lowercased())"
    }

    public init?(infoDictionary: [String: Any]?) {
        self.init(host: infoDictionary?[Self.hostKey] as? String)
    }
}
