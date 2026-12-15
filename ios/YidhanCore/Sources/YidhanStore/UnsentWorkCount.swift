import Foundation
import GRDB
import YidhanCore

/// What a user's local files hold that the server does not, for the sign-out
/// confirmation. Reads row ids and file names only: no key, nothing decrypted.
///
/// A note counts once, whichever of these it has:
/// - a queued write (`syncQueue`, pending or blocked) for the note or one of its tag links;
/// - a row that is not synced (`syncStatus` pending or conflict);
/// - a kept draft (`drafts/<noteId>[.n].draft`).
///
/// Queued tag writes with no note behind them are `.otherChanges`. Anything that cannot
/// be read is `.unknown`, never `.nothing`.
@MainActor
enum UnsentWorkCount {
    struct Found {
        var noteIds: Set<String> = []
        var otherChanges = false
    }

    /// Reads `<root>/<userId>/` only. A user folder that does not exist holds nothing.
    static func read(userId: LowercaseUUID, root: URL?, open store: LocalNoteDatabase?) -> UnsentWork {
        guard let root else { return .unknown }
        let userDirectory = root.appendingPathComponent(userId.value, isDirectory: true)
        let files = FileManager.default
        var isDirectory: ObjCBool = false
        guard files.fileExists(atPath: userDirectory.path, isDirectory: &isDirectory) else { return .nothing }
        guard isDirectory.boolValue else { return .unknown }

        var found = Found()
        do {
            if let store, store.userId == userId,
               store.databaseURL.standardizedFileURL == userDirectory.appendingPathComponent("notes.sqlite").standardizedFileURL {
                try store.queue.read { try add(from: $0, to: &found) }
            } else {
                let database = userDirectory.appendingPathComponent("notes.sqlite", isDirectory: false)
                if files.fileExists(atPath: database.path) {
                    try readOnly(database) { try add(from: $0, to: &found) }
                }
            }
            try addDrafts(in: userDirectory.appendingPathComponent("drafts", isDirectory: true), to: &found)
        } catch {
            return .unknown
        }
        if !found.noteIds.isEmpty { return .notes(found.noteIds.count) }
        return found.otherChanges ? .otherChanges : .nothing
    }

    /// Opens the file read-only: no migration, no write, no journal left behind.
    private static func readOnly(_ url: URL, _ body: (Database) throws -> Void) throws {
        var configuration = Configuration()
        configuration.readonly = true
        configuration.label = "YidhanUnsentWork"
        configuration.busyMode = .timeout(2)
        let queue = try DatabaseQueue(path: url.path, configuration: configuration)
        defer { try? queue.close() }
        try queue.read(body)
    }

    private static func add(from db: Database, to found: inout Found) throws {
        let rows = try Row.fetchAll(db, sql: "SELECT entityType, entityId FROM syncQueue WHERE status IN ('pending', 'blocked')")
        for row in rows {
            let type: String = row["entityType"]
            let id: String = row["entityId"]
            switch type {
            case QueueEntityType.note.rawValue:
                found.noteIds.insert(id)
            case QueueEntityType.noteTag.rawValue:
                if let parts = LocalNoteDatabase.noteTagParts(id) {
                    found.noteIds.insert(parts.noteId)
                } else {
                    found.otherChanges = true
                }
            default:
                found.otherChanges = true
            }
        }
        let unsynced = try String.fetchAll(db, sql: "SELECT id FROM notes WHERE syncStatus IN ('pending', 'conflict')")
        found.noteIds.formUnion(unsynced)
    }

    /// Every `.draft` file names its note. A folder that is there but cannot be listed
    /// throws, so the answer is `.unknown`.
    private static func addDrafts(in folder: URL, to found: inout Found) throws {
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        for name in names where name.hasSuffix(".draft") {
            let slot = String(name.dropLast(".draft".count))
            if let noteId = KeptDrafts.noteId(ofSlot: slot) {
                found.noteIds.insert(noteId.value)
            } else {
                found.otherChanges = true
            }
        }
    }
}

extension NoteSyncHost {
    /// `SessionSync.unsentWork`: the open store when it is `userId`'s, otherwise a
    /// read-only look at `userId`'s own file. Never another user's folder.
    public func unsentWork(for userId: LowercaseUUID) -> UnsentWork {
        let open = session.flatMap { $0.userId == userId && !$0.isClosed ? $0.store : nil }
        return UnsentWorkCount.read(userId: userId, root: localDataDirectory, open: open)
    }
}
