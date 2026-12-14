import Foundation

// The rows a library pull reads, as the server sends them. The web reads the same three
// tables: `notes` and `tags` with `select('*')` ordered by `id` (`fetchAllPaginated` in
// `src/lib/supabase.ts`), and `note_tags` with `select('note_id, tag_id')` ordered by
// `note_id`, then `tag_id` (`reconcileNoteTags` in `src/services/noteTagSync.ts`). Each is
// read in pages of 1000 until a short page, so an account with more rows is read whole.
//
// Only the fields the library uses are decoded. Extra columns are ignored.

/// One `notes` row. The plaintext `title` and `content` columns are kept only so the
/// read can refuse a row that carries text in them.
public struct ServerNoteRow: Decodable, Equatable, Sendable {
    public var id: String
    public var userId: String?
    public var title: String?
    public var content: String?
    public var encryptedPayload: String?
    public var encryptionIv: String?
    public var encryptionVersion: Int?
    public var contentHash: String?
    public var pinned: Bool?
    public var deletedAt: String?
    public var createdAt: String?
    public var updatedAt: String?
    public var displayUpdatedAt: String?

    public init(
        id: String,
        userId: String?,
        title: String? = "",
        content: String? = "",
        encryptedPayload: String? = nil,
        encryptionIv: String? = nil,
        encryptionVersion: Int? = nil,
        contentHash: String? = nil,
        pinned: Bool? = false,
        deletedAt: String? = nil,
        createdAt: String? = nil,
        updatedAt: String? = nil,
        displayUpdatedAt: String? = nil
    ) {
        self.id = id
        self.userId = userId
        self.title = title
        self.content = content
        self.encryptedPayload = encryptedPayload
        self.encryptionIv = encryptionIv
        self.encryptionVersion = encryptionVersion
        self.contentHash = contentHash
        self.pinned = pinned
        self.deletedAt = deletedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.displayUpdatedAt = displayUpdatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case userId = "user_id"
        case title, content
        case encryptedPayload = "encrypted_payload"
        case encryptionIv = "encryption_iv"
        case encryptionVersion = "encryption_version"
        case contentHash = "content_hash"
        case pinned
        case deletedAt = "deleted_at"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case displayUpdatedAt = "display_updated_at"
    }

    /// The encryption fields, for `NoteCipher.read`.
    public var storedFields: StoredNoteFields {
        StoredNoteFields(
            title: title,
            content: content,
            encryptedPayload: encryptedPayload,
            encryptionIv: encryptionIv,
            encryptionVersion: encryptionVersion,
            contentHash: contentHash
        )
    }
}

/// One `tags` row. Tag names and colours are plaintext by design (`CLAUDE.md`).
public struct ServerTagRow: Decodable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var color: String?

    public init(id: String, name: String, color: String? = nil) {
        self.id = id
        self.name = name
        self.color = color
    }
}

/// One `note_tags` row.
public struct ServerNoteTagRow: Decodable, Equatable, Sendable {
    public var noteId: String
    public var tagId: String

    public init(noteId: String, tagId: String) {
        self.noteId = noteId
        self.tagId = tagId
    }

    enum CodingKeys: String, CodingKey {
        case noteId = "note_id"
        case tagId = "tag_id"
    }
}

/// Everything one pull read. Only a pull that read every page of every table returns
/// this; a pull that fails part way throws, so a half library is never shown as whole.
public struct PulledRows: Equatable, Sendable {
    public var notes: [ServerNoteRow]
    public var tags: [ServerTagRow]
    public var noteTags: [ServerNoteTagRow]

    public init(notes: [ServerNoteRow], tags: [ServerTagRow] = [], noteTags: [ServerNoteTagRow] = []) {
        self.notes = notes
        self.tags = tags
        self.noteTags = noteTags
    }
}

/// Reads the signed-in user's notes, tags and note-tag links. It has no way to write.
///
/// `userId` is the user whose vault is open. A pull whose stored session belongs to
/// anyone else throws `VaultProcedureError.accountChanged` and returns nothing.
///
/// Errors: `AuthGatewayError.network` when offline, `.server` for any other failure
/// (a failed page included), `.sessionRejected` when the server refuses the session even
/// after one refresh, and `VaultProcedureError.accountChanged` when the stored session
/// changed user while the pull ran.
public protocol NotePuller: Sendable {
    func pull(for userId: LowercaseUUID) async throws -> PulledRows
}
