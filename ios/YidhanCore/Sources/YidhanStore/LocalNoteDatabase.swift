import Foundation
import GRDB
import YidhanCore

/// The local notes table and sync queue for one signed-in user, in SQLite through GRDB
/// (milestone 167, session 6).
///
/// Ciphertext only. The notes table has no title or content column, and nothing
/// decrypted is ever handed to SQLite, so its journal and temp files cannot hold any
/// either. Queue operations are in `SyncQueue.swift`, the drain in `SyncDrain.swift`
/// (168-1), and the server writes in `ServerSyncTransport.swift` and
/// `SyncWriteStore.swift` (168-2). Pulls and realtime are later 168 sessions.
///
/// One file per user: `<directory>/<userId>/notes.sqlite`. Signing in as another user
/// opens another file, so the second user sees none of the first user's rows, and the
/// first user's queued edits are still there when they sign back in.
///
/// Web reference: the Dexie database in `src/lib/offlineDb.ts` (`notes` and
/// `syncQueue`), written by `createEncryptedNote` and `updateEncryptedNote` in
/// `src/services/encryptedNotes.ts`.
public final class LocalNoteDatabase: NoteWriteStore, @unchecked Sendable {
    public enum Failure: Error, Equatable {
        /// `EditingPermission` does not allow this user to write. Until 168, only the
        /// configured test account may.
        case editingNotAllowed
        /// The write is for another user.
        case wrongUser
        /// An update for a note that has no row here. The web throws the same
        /// (`updateEncryptedNote`: "not found in offline database").
        case noteMissing
        /// The file was written by a newer build, with migrations this build does not
        /// know. It is never downgraded.
        case newerSchema
        /// The server database is known to be behind the migration level this build
        /// requires (`SchemaGuard`). Every write is refused until it catches up.
        case databaseBehind(appliedVersion: Int, requiredVersion: Int)
        /// A note create or update must go through `apply`, which writes the row and
        /// its entry together. `enqueue` refuses it.
        case notQueueable
        /// An entry whose operation does not fit its entity type, or a noteTag id that
        /// is not `<noteId>:<tagId>`.
        case invalidEntry
        /// The drain's transport is for another user.
        case transportForAnotherUser
        /// A tag name clash repair found a link it did not re-point, so it kept the
        /// local tag (168-2).
        case tagStillLinked
    }

    public let userId: LowercaseUUID
    public let databaseURL: URL
    private let testAccount: TestAccountSetting
    let queue: DatabaseQueue
    /// The server's schema answer. Every write checks it (`checkWritable`).
    public let schemaGate: SchemaGate

    /// Tests use this to fail a write between the row and the queue entry.
    var betweenRowAndQueue: ((Database) throws -> Void)?
    /// Tests use this to fail the write that records a send's outcome, inside its
    /// transaction, as a crash after the send would.
    var beforeRecordingOutcome: ((QueueEntryRow) throws -> Void)?
    /// Tests use this to add a link inside a tag repair's transaction, just before the
    /// local duplicate would be deleted.
    var beforeDeletingRepairedTag: ((Database) throws -> Void)?
    /// Tests use this to fail a conflict resolve between its copy and its choice, as a
    /// crash there would (168-4).
    var afterSavingConflictCopy: (() throws -> Void)?

    // MARK: Opening

    /// Where the per-user databases live: `Application Support/Yidhan/LocalNotes`.
    public static func defaultDirectory() throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return support.appendingPathComponent("Yidhan", isDirectory: true).appendingPathComponent("LocalNotes", isDirectory: true)
    }

    /// Opens, creating and migrating if needed, the database for `userId`. Refused
    /// before anything touches the disk when `EditingPermission` does not allow the user.
    ///
    /// `schemaGate` is the app's shared schema answer. The default fails open, as the
    /// web does before its check answers; the app passes the gate its check updates.
    public static func open(
        userId: LowercaseUUID,
        testAccount: TestAccountSetting,
        directory: URL? = nil,
        schemaGate: SchemaGate = SchemaGate()
    ) throws -> LocalNoteDatabase {
        guard EditingPermission.allowsEditing(userId: userId, testAccount: testAccount) else {
            throw Failure.editingNotAllowed
        }
        return try openWithoutPermissionCheck(userId: userId, testAccount: testAccount, directory: directory, schemaGate: schemaGate)
    }

    /// Opens without the permission check, so tests can show that `apply` checks again.
    static func openWithoutPermissionCheck(
        userId: LowercaseUUID,
        testAccount: TestAccountSetting,
        directory: URL?,
        schemaGate: SchemaGate = SchemaGate()
    ) throws -> LocalNoteDatabase {
        let root = try directory ?? defaultDirectory()
        let userDirectory = root.appendingPathComponent(userId.value, isDirectory: true)
        try StoreFiles.prepareDirectory(root)
        try StoreFiles.prepareDirectory(userDirectory)
        let url = userDirectory.appendingPathComponent("notes.sqlite", isDirectory: false)

        var configuration = Configuration()
        configuration.label = "YidhanLocalNotes"
        configuration.prepareDatabase { db in
            // Sorts and temporary indexes stay in memory, not in temp files.
            try db.execute(sql: "PRAGMA temp_store = MEMORY")
        }
        let queue = try DatabaseQueue(path: url.path, configuration: configuration)
        let migrator = StoreSchema.migrator
        if try queue.read({ try migrator.hasBeenSuperseded($0) }) {
            throw Failure.newerSchema
        }
        try migrator.migrate(queue)
        try StoreFiles.protect(url)
        return LocalNoteDatabase(userId: userId, url: url, testAccount: testAccount, queue: queue, schemaGate: schemaGate)
    }

    private init(userId: LowercaseUUID, url: URL, testAccount: TestAccountSetting, queue: DatabaseQueue, schemaGate: SchemaGate) {
        self.userId = userId
        databaseURL = url
        self.testAccount = testAccount
        self.queue = queue
        self.schemaGate = schemaGate
    }

    // MARK: Writing

    /// Writes the note row and its queue entry in one transaction: both or neither.
    ///
    /// - No row and a new note: inserts the row as `pending` and queues `create`.
    /// - A row: updates its ciphertext and times, moves `synced` to `pending`, deletes
    ///   the note's earlier queued `update` entries and queues one `update`. That is
    ///   `updateEncryptedNote`'s compaction, which deletes every earlier `update` entry
    ///   for the note, blocked ones included. A queued `create` stays.
    /// - No row and not a new note: refused with `noteMissing`.
    public func apply(_ write: NoteWrite) throws {
        try checkWritable(write.userId)
        let now = Self.milliseconds(write.savedAt)
        let encrypted = write.encrypted
        try queue.write { db in
            let existing = try String.fetchOne(db, sql: "SELECT syncStatus FROM notes WHERE id = ?", arguments: [write.noteId.value])
            let operation: String
            if let existing {
                try db.execute(
                    sql: """
                    UPDATE notes SET
                      updatedAt = ?, localUpdatedAt = ?, syncStatus = ?,
                      encryptedPayload = ?, encryptionIv = ?, encryptionVersion = ?, contentHash = ?
                    WHERE id = ?
                    """,
                    arguments: [
                        now, now, existing == "synced" ? "pending" : existing,
                        encrypted.ciphertext, encrypted.iv, encrypted.version, encrypted.contentHash,
                        write.noteId.value,
                    ]
                )
                operation = "update"
            } else if write.isNewNote {
                try db.execute(
                    sql: """
                    INSERT INTO notes (
                      id, userId, pinned, deletedAt, createdAt, updatedAt, syncStatus,
                      lastSyncedAt, serverUpdatedAt, localUpdatedAt,
                      encryptedPayload, encryptionIv, encryptionVersion, contentHash, confirmedContentHash
                    ) VALUES (?, ?, 0, NULL, ?, ?, 'pending', NULL, NULL, ?, ?, ?, ?, ?, NULL)
                    """,
                    arguments: [
                        write.noteId.value, write.userId.value, now, now, now,
                        encrypted.ciphertext, encrypted.iv, encrypted.version, encrypted.contentHash,
                    ]
                )
                operation = "create"
            } else {
                throw Failure.noteMissing
            }

            try betweenRowAndQueue?(db)

            if operation == "update" {
                try db.execute(
                    sql: "DELETE FROM syncQueue WHERE entityType = 'note' AND entityId = ? AND operation = 'update'",
                    arguments: [write.noteId.value]
                )
            }
            try Self.insertQueueEntry(
                db,
                operation: operation,
                entityType: "note",
                entityId: write.noteId.value,
                payload: Self.notePayload(encrypted, includePinned: operation == "create"),
                at: now
            )
        }
    }

    #if DEBUG
    /// Debug only: puts an encrypted note in the table as if a pull had stored it
    /// (`synced`, no queue entry), so the debug screen can open it. Nothing in a release
    /// build pulls into this table before 168.
    public func insertSyncedNoteForDebug(noteId: LowercaseUUID, encrypted: EncryptedNote, at date: Date) throws {
        try checkWritable(userId)
        let time = Self.milliseconds(date)
        try queue.write { db in
            try db.execute(
                sql: """
                INSERT INTO notes (
                  id, userId, pinned, deletedAt, createdAt, updatedAt, syncStatus,
                  lastSyncedAt, serverUpdatedAt, localUpdatedAt,
                  encryptedPayload, encryptionIv, encryptionVersion, contentHash, confirmedContentHash
                ) VALUES (?, ?, 0, NULL, ?, ?, 'synced', ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    noteId.value, userId.value, time, time, time, time, time,
                    encrypted.ciphertext, encrypted.iv, encrypted.version, encrypted.contentHash, encrypted.contentHash,
                ]
            )
        }
    }
    #endif

    /// Runs before every write: local saves, queue changes and the drain.
    func checkWritable(_ writeUserId: LowercaseUUID) throws {
        // The same check the UI makes, here again, so a UI bug cannot write.
        guard EditingPermission.allowsEditing(userId: userId, testAccount: testAccount) else {
            throw Failure.editingNotAllowed
        }
        guard writeUserId == userId else { throw Failure.wrongUser }
        if case .databaseBehind(let applied, let required) = schemaGate.compatibility {
            throw Failure.databaseBehind(appliedVersion: applied, requiredVersion: required)
        }
    }

    /// `createPendingSyncQueueEntry` in `offlineDb.ts`.
    static func insertQueueEntry(
        _ db: Database,
        operation: String,
        entityType: String,
        entityId: String,
        payload: String,
        at time: Int64
    ) throws {
        try db.execute(
            sql: """
            INSERT INTO syncQueue (
              clientMutationId, operation, entityType, entityId, payload, createdAt,
              retryCount, status, lastError, lastAttemptAt, blockedAt, updatedAt
            ) VALUES (?, ?, ?, ?, ?, ?, 0, 'pending', NULL, NULL, NULL, ?)
            """,
            arguments: [UUID().uuidString.lowercased(), operation, entityType, entityId, payload, time, time]
        )
    }

    /// The queue payload `createEncryptedNote` and `updateEncryptedNote` write: empty
    /// plaintext columns and the four encryption fields, in the server's column names.
    /// `pinned` only on a create. Keys sorted, so the bytes are stable.
    static func notePayload(_ encrypted: EncryptedNote, includePinned: Bool) -> String {
        var object: [String: Any] = [
            "title": "",
            "content": "",
            "encrypted_payload": encrypted.ciphertext,
            "encryption_iv": encrypted.iv,
            "encryption_version": encrypted.version,
            "content_hash": encrypted.contentHash,
        ]
        if includePinned { object["pinned"] = false }
        // Only strings, an integer and a boolean: serialization cannot fail.
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// `Date.now()` on the web: whole milliseconds since 1970.
    static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded(.down))
    }

    // MARK: Reading

    public func note(id: LowercaseUUID) throws -> StoredNoteRow? {
        try queue.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM notes WHERE id = ?", arguments: [id.value]).map(StoredNoteRow.init(row:))
        }
    }

    /// Every queue entry, oldest first.
    public func queueEntries() throws -> [QueueEntryRow] {
        try queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM syncQueue ORDER BY createdAt, id").map(QueueEntryRow.init(row:))
        }
    }

    public func counts() throws -> (notes: Int, queue: Int) {
        try queue.read { db in
            let notes = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM notes") ?? 0
            let queued = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM syncQueue") ?? 0
            return (notes, queued)
        }
    }

    /// The `CREATE` statements, for the schema dump.
    public func schemaSQL() throws -> [String] {
        try queue.read { db in
            try String.fetchAll(db, sql: "SELECT sql FROM sqlite_master WHERE sql IS NOT NULL AND name NOT LIKE 'sqlite_%' ORDER BY type DESC, name")
        }
    }
}

/// A stored note row. Times are milliseconds since 1970, as on the web.
public struct StoredNoteRow: Equatable, Sendable {
    public let id: String
    public let userId: String
    public let pinned: Bool
    public let deletedAt: Int64?
    public let createdAt: Int64
    public let updatedAt: Int64
    public let syncStatus: String
    public let lastSyncedAt: Int64?
    public let serverUpdatedAt: Int64?
    public let localUpdatedAt: Int64
    public let encryptedPayload: String
    public let encryptionIv: String
    public let encryptionVersion: Int
    public let contentHash: String
    public let confirmedContentHash: String?
    /// The server's `updated_at` as it was sent, from the last confirmed write (168-2).
    /// Null until then. Never parsed for a comparison or a filter.
    public let serverUpdatedAtRaw: String?

    init(row: Row) {
        id = row["id"]
        userId = row["userId"]
        pinned = row["pinned"]
        deletedAt = row["deletedAt"]
        createdAt = row["createdAt"]
        updatedAt = row["updatedAt"]
        syncStatus = row["syncStatus"]
        lastSyncedAt = row["lastSyncedAt"]
        serverUpdatedAt = row["serverUpdatedAt"]
        localUpdatedAt = row["localUpdatedAt"]
        encryptedPayload = row["encryptedPayload"]
        encryptionIv = row["encryptionIv"]
        encryptionVersion = row["encryptionVersion"]
        contentHash = row["contentHash"]
        confirmedContentHash = row["confirmedContentHash"]
        serverUpdatedAtRaw = row["serverUpdatedAtRaw"]
    }

    /// The fields `NoteCipher.read` and `NoteForEditing.open` take. The plaintext
    /// columns are empty: this table has none.
    public var fields: StoredNoteFields {
        StoredNoteFields(
            title: "",
            content: "",
            encryptedPayload: encryptedPayload,
            encryptionIv: encryptionIv,
            encryptionVersion: encryptionVersion,
            contentHash: contentHash
        )
    }
}

/// A sync queue entry (`SyncQueueEntry` in `offlineDb.ts`).
public struct QueueEntryRow: Equatable, Sendable {
    public let id: Int64
    public let clientMutationId: String
    public let operation: String
    public let entityType: String
    public let entityId: String
    /// JSON, as the web's `payload`.
    public let payload: String
    public let createdAt: Int64
    public let retryCount: Int
    public let status: String
    public let lastError: String?
    public let lastAttemptAt: Int64?
    public let blockedAt: Int64?
    public let updatedAt: Int64

    init(row: Row) {
        id = row["id"]
        clientMutationId = row["clientMutationId"]
        operation = row["operation"]
        entityType = row["entityType"]
        entityId = row["entityId"]
        payload = row["payload"]
        createdAt = row["createdAt"]
        retryCount = row["retryCount"]
        status = row["status"]
        lastError = row["lastError"]
        lastAttemptAt = row["lastAttemptAt"]
        blockedAt = row["blockedAt"]
        updatedAt = row["updatedAt"]
    }

    /// For tests of the batch builder, which needs no database.
    init(
        id: Int64,
        clientMutationId: String = UUID().uuidString.lowercased(),
        operation: String,
        entityType: String,
        entityId: String,
        payload: String = "{}",
        createdAt: Int64 = 0,
        retryCount: Int = 0,
        status: String = "pending",
        lastError: String? = nil,
        lastAttemptAt: Int64? = nil,
        blockedAt: Int64? = nil,
        updatedAt: Int64 = 0
    ) {
        self.id = id
        self.clientMutationId = clientMutationId
        self.operation = operation
        self.entityType = entityType
        self.entityId = entityId
        self.payload = payload
        self.createdAt = createdAt
        self.retryCount = retryCount
        self.status = status
        self.lastError = lastError
        self.lastAttemptAt = lastAttemptAt
        self.blockedAt = blockedAt
        self.updatedAt = updatedAt
    }

    /// `entityType:entityId`, the key the batch builder splits on.
    public var entityKey: String { "\(entityType):\(entityId)" }
}
