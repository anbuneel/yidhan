import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// Shared by the pull tests (168-3). They run the real `SyncPuller` and
// `SupabaseNoteWriteServer` against `FakeWriteServer`. Every id, name and ciphertext
// here is fake.

extension WriteHarness {
    func puller(pageSize: Int = SyncPuller.defaultPageSize) throws -> SyncPuller {
        let now = clock
        return try SyncPuller(store: store, server: try server(), testAccount: Kit.testAccount, pageSize: pageSize, now: { now })
    }

    func engine(pageSize: Int = SyncPuller.defaultPageSize) throws -> SyncEngine {
        try SyncEngine(puller: try puller(pageSize: pageSize), drain: try drain())
    }

    @discardableResult
    func pull(pageSize: Int = SyncPuller.defaultPageSize) async throws -> PullResult {
        try await puller(pageSize: pageSize).pull()
    }

    /// A note another device saved: an encrypted server row with a fresh `updated_at`.
    @discardableResult
    func serverNote(
        id: String = SyncKit.id(),
        hash: String? = nil,
        createdAt: String = "2026-12-01T09:00:00.000000+00:00",
        displayUpdatedAt: String? = nil,
        deletedAt: String? = nil,
        pinned: Bool = false,
        encryptionVersion: Int = 1,
        title: String = "",
        content: String = ""
    ) -> String {
        let stamp = fake.nextStamp()
        fake.put(FakeWriteServer.NoteRow(
            userId: Kit.testUser.value, id: id, title: title, content: content, pinned: pinned,
            deletedAt: deletedAt, createdAt: createdAt, displayUpdatedAt: displayUpdatedAt ?? stamp, updatedAt: stamp,
            encryptedPayload: "c2VydmVyLWNpcGhlcnRleHQt\(id.prefix(8))", encryptionIv: "c2VydmVyLWl2",
            encryptionVersion: encryptionVersion, contentHash: hash ?? "server-hash-\(id.prefix(8))"
        ))
        return id
    }

    @discardableResult
    func serverTag(id: String = SyncKit.id(), name: String = "Fake tag", color: String = "gold") -> String {
        let stamp = fake.nextStamp()
        fake.putTag(FakeWriteServer.TagRow(userId: Kit.testUser.value, id: id, name: name, color: color, createdAt: stamp, updatedAt: stamp))
        return id
    }

    func serverLink(_ noteId: String, _ tagId: String) {
        fake.putLink(FakeWriteServer.Link(userId: Kit.testUser.value, noteId: noteId, tagId: tagId))
    }

    /// A note this device made and pushed: synced here and on the server.
    func syncedLocalNote() async throws -> String {
        let id = try createNote()
        try await runDrain()
        return id
    }

    func localTag(_ id: String) throws -> StoredTagRow? { try store.tag(id: id) }

    func localLinks() throws -> Set<String> { Set(try store.noteTagLinks().map { "\($0.noteId):\($0.tagId)" }) }

    func queueSnapshot() throws -> [QueueEntryRow] { try store.queueEntries() }

    /// Every row of every local table, for "nothing changed" checks.
    func storeSnapshot() throws -> [String] {
        try store.queue.read { db in
            var out: [String] = []
            for table in ["notes", "tags", "noteTags", "syncQueue", "noteConflicts"] {
                for row in try Row.fetchAll(db, sql: "SELECT * FROM \(table) ORDER BY 1, 2") {
                    out.append("\(table) \(row.description)")
                }
            }
            return out
        }
    }

    /// Sets local columns directly, as an earlier state of the store would have them.
    func setLocal(_ noteId: String, _ assignments: String, _ arguments: StatementArguments = []) throws {
        try writeDirectly { db in
            try db.execute(sql: "UPDATE notes SET \(assignments) WHERE id = ?", arguments: arguments + [noteId])
        }
    }

    /// A synced local tag and link, as an earlier pull stored them.
    func seedSyncedTag(_ tagId: String, name: String = "Fake tag", color: String = "gold", status: String = "synced") throws {
        try writeDirectly { db in
            try db.execute(
                sql: "INSERT INTO tags (id, userId, name, color, createdAt, syncStatus, lastSyncedAt, serverUpdatedAt, localUpdatedAt) VALUES (?, ?, ?, ?, 1, ?, 1, 1, 1)",
                arguments: [tagId, Kit.testUser.value, name, color, status]
            )
        }
    }

    func seedLink(_ noteId: String, _ tagId: String, status: String = "synced") throws {
        try writeDirectly { db in
            try db.execute(sql: "INSERT INTO noteTags (noteId, tagId, syncStatus, lastSyncedAt) VALUES (?, ?, ?, 1)", arguments: [noteId, tagId, status])
        }
    }
}

extension WriteRequest {
    /// A request is a pull read: a paged GET. The writes' own reads are not paged.
    var isPullRead: Bool { isRest && method == "GET" && value("order") != nil }
}
