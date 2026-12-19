import Foundation

/// The restore of a `.yidhan` backup into the signed-in account (173-1). The checks are
/// the web importer's (`useImport.ts`, `importFile.ts`); the write is `YidhanStore`'s.
public enum BackupRestore {
    /// `MAX_IMPORT_FILE_SIZE`: the import screen refuses a larger file before it opens it.
    public static let maxFileByteCount = 10 * 1024 * 1024
}

/// A restore plan encrypted for one account, ready for the store: every note sealed
/// under the account key with its own new id, as `createEncryptedNotesBatch` seals an
/// import. Only `prepare` makes one, so nothing unencrypted reaches the store.
public struct PreparedRestore: Sendable {
    public struct Note: Sendable {
        public let noteId: LowercaseUUID
        public let encrypted: EncryptedNote
        public let pinned: Bool
        public let createdAt: Date
        public let updatedAt: Date
        public let tagKeys: [String]
    }

    public let userId: LowercaseUUID
    public let notes: [Note]
    public let tags: [BackupRestorePlan.Tag]

    /// Encrypts every note. Throws if the key is wiped partway (a lock), or when
    /// `isCancelled` turns true; nothing is returned then.
    public static func prepare(
        _ plan: BackupRestorePlan,
        userId: LowercaseUUID,
        keys: MasterKey,
        isCancelled: () -> Bool = { Task.isCancelled }
    ) throws -> PreparedRestore {
        var notes: [Note] = []
        notes.reserveCapacity(plan.notes.count)
        for note in plan.notes {
            if isCancelled() { throw CancellationError() }
            let noteId = LowercaseUUID(UUID())
            let validated = try ValidatedNote(title: note.title, content: note.content)
            let encrypted = try NoteCipher.encrypt(validated, noteId: noteId, userId: userId, keys: keys)
            notes.append(Note(noteId: noteId, encrypted: encrypted, pinned: note.pinned, createdAt: note.createdAt, updatedAt: note.updatedAt, tagKeys: note.tagKeys))
        }
        return PreparedRestore(userId: userId, notes: notes, tags: plan.tags)
    }
}
