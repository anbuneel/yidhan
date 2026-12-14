import CryptoKit
import Foundation

/// A tag as a plain label.
public struct LibraryTag: Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    /// The stored colour name, as the server sent it. The library does not show it; the
    /// export writes it (`exportNotesToJSON` carries each tag's colour).
    public let color: String?

    public init(id: String, name: String, color: String? = nil) {
        self.id = id
        self.name = name
        self.color = color
    }
}

/// Where a note stands with the server, for a library read from the local store
/// (168-5). The read-only library has none.
public enum LibraryNoteSyncState: Equatable, Sendable {
    /// The server has this version, confirmed by its content hash.
    case synced
    /// Saved on this device. Not yet confirmed by the server.
    case pending
    /// Changed here and on another device. Both versions are kept until the reader
    /// chooses (`ConflictScreen`). Writes for it wait.
    case conflict
}

/// One note in the library, decrypted in memory.
///
/// A locked note (`decryptionFailed`) has an empty title and content and no preview. It
/// is shown as a locked card and never opened in the reader.
public struct LibraryNote: Equatable, Sendable, Identifiable {
    public let id: LowercaseUUID
    public let title: String
    public let content: String
    public let decryptionFailed: Bool
    public let pinned: Bool
    public let createdAt: Date?
    /// `display_updated_at`, or `updated_at` when that is missing, as on the web.
    public let updatedAt: Date?
    public let tags: [LibraryTag]
    /// Nil for a locked note.
    public let preview: NotePreview?
    /// Nil in the read-only library, which pulls from the server and keeps nothing.
    public let syncState: LibraryNoteSyncState?

    public init(
        id: LowercaseUUID,
        title: String,
        content: String,
        decryptionFailed: Bool,
        pinned: Bool,
        createdAt: Date?,
        updatedAt: Date?,
        tags: [LibraryTag],
        preview: NotePreview?,
        syncState: LibraryNoteSyncState? = nil
    ) {
        self.id = id
        self.title = title
        self.content = content
        self.decryptionFailed = decryptionFailed
        self.pinned = pinned
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.tags = tags
        self.preview = preview
        self.syncState = syncState
    }

    /// The date a row shows: the last edit, or the creation date when that is missing.
    public var shownDate: Date? { updatedAt ?? createdAt }

    /// The date that decides the chapter (`chapterDate` in `temporalGrouping.ts`).
    var chapterDate: Date { updatedAt ?? createdAt ?? Date(timeIntervalSince1970: 0) }

    /// `compareNotes` with the default sort: newest edit first, then by id.
    static func newestEditFirst(_ a: LibraryNote, _ b: LibraryNote) -> Bool {
        let left = a.updatedAt?.timeIntervalSince1970 ?? 0
        let right = b.updatedAt?.timeIntervalSince1970 ?? 0
        if left != right { return left > right }
        return a.id.value < b.id.value
    }
}

/// Turns pulled rows into the library: checks every row, decrypts the notes not in the
/// trash, and joins their tags.
///
/// The rules come from `CLAUDE.md` ("Encrypted reads fail closed — but a locked note is
/// not a plaintext one"):
///
/// - A plaintext row anywhere, in the trash included, fails the whole read. Nothing is
///   returned, so nothing is shown. There is no permissive fallback.
/// - A row whose ciphertext does not open is a locked note.
/// - A row for another user id is never decrypted. The server's row-level security
///   should make it impossible; if one arrives it is checked for plaintext and then
///   shown locked, as the web would show it (its AAD names another user).
/// - A note in the trash (`deleted_at` set) is left out and never decrypted. Expired
///   notes are not cleaned up: that is a write.
public enum LibraryBuilder {
    public enum Failure: Error, Equatable, Sendable {
        /// A row is not encrypted, or carries text in its plaintext columns.
        case plaintextRow
        /// A row's id is not a UUID. It cannot be checked, so the read fails.
        case malformedRow
    }

    public static func build(_ rows: PulledRows, keys: MasterKey, userId: LowercaseUUID) throws(Failure) -> [LibraryNote] {
        let tagsById = Dictionary(rows.tags.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        var tagIdsByNote: [String: [String]] = [:]
        for link in rows.noteTags {
            tagIdsByNote[link.noteId.lowercased(), default: []].append(link.tagId)
        }

        var notes: [LowercaseUUID: LibraryNote] = [:]
        for row in rows.notes {
            guard let noteId = LowercaseUUID(row.id) else { throw .malformedRow }
            let isOwn = row.userId.flatMap(LowercaseUUID.init) == userId
            let isTrashed = !(row.deletedAt ?? "").isEmpty

            let read: ReadNote
            do {
                if isOwn && !isTrashed {
                    read = try NoteCipher.read(row.storedFields, noteId: noteId, userId: userId, keys: keys)
                } else {
                    // The plaintext checks still run; a key no one has opens nothing.
                    read = try NoteCipher.read(row.storedFields, noteId: noteId, userId: userId, key: SymmetricKey(size: .bits256))
                }
            } catch {
                throw .plaintextRow
            }
            guard !isTrashed else { continue }

            let opened = isOwn && !read.decryptionFailed
            let tags = (tagIdsByNote[noteId.value] ?? [])
                .compactMap { tagsById[$0] }
                .map { LibraryTag(id: $0.id, name: $0.name, color: $0.color) }
                .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
            notes[noteId] = LibraryNote(
                id: noteId,
                title: opened ? read.title : "",
                content: opened ? read.content : "",
                decryptionFailed: !opened,
                pinned: row.pinned ?? false,
                createdAt: LibraryTime.parse(row.createdAt),
                updatedAt: LibraryTime.parse(row.displayUpdatedAt) ?? LibraryTime.parse(row.updatedAt),
                tags: tags,
                preview: opened ? NotePreview.make(title: read.title, content: read.content) : nil
            )
        }
        return notes.values.sorted(by: LibraryNote.newestEditFirst)
    }
}
