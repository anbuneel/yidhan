import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// Shared by the "Retry blocked changes" tests: the real session, store, transport and
// `SupabaseNoteWriteServer` against `FakeWriteServer`. No socket, no real server. Every
// id, title, tag name and word here is made up.

@MainActor
extension HostHarness {
    /// A tag whose create the server refuses once with `42501`: it blocks at once.
    /// Returns the tag's id.
    @discardableResult
    func blockedTag(named name: String = "Fake blocked", message: String = "new row violates row-level security policy for table \"tags\"") async throws -> String {
        fake.script(.pgError(403, code: "42501", message: message)) { request in
            request.method == "POST" && request.table == "tags" && request.bodyObject?["name"] as? String == name
        }
        let tag = try actions().createTag(named: name).get()
        await session.settle()
        let entry = try #require(queue.first { $0.entityType == "tag" && $0.entityId == tag.id })
        #expect(entry.status == "blocked")
        return tag.id
    }

    /// Waits up to 20 seconds for `condition`. The CI runner is slow: a 20 ms retry
    /// delay and five tries can take several seconds there.
    func eventually(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<2000 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Requests whose method and table match, as `METHOD table`.
    func count(_ method: String, _ table: String, since mark: Int = 0) -> Int {
        Array(restRequests.dropFirst(mark)).filter { $0.method == method && $0.table == table }.count
    }

    /// Every column of every queue entry, to compare before and after.
    func queueRows() throws -> [[String: DatabaseValue]] { try rows("SELECT * FROM syncQueue ORDER BY id") }

    /// Every column of every note row.
    func noteRows() throws -> [[String: DatabaseValue]] { try rows("SELECT * FROM notes ORDER BY id") }

    private func rows(_ sql: String) throws -> [[String: DatabaseValue]] {
        try store.queue.read { db in
            try Row.fetchAll(db, sql: sql).map { row in
                Dictionary(uniqueKeysWithValues: row.columnNames.map { ($0, row[$0] as DatabaseValue) })
            }
        }
    }

    /// Puts a queue entry straight into the table, as a past drain would have left it.
    func insertEntry(_ operation: String, _ entityType: String, _ entityId: String, payload: String = "{\"pinned\":true}", status: String = "pending", retryCount: Int = 0, lastError: String? = nil, lastAttemptAt: Date? = nil) throws {
        try store.queue.write { db in
            try LocalNoteDatabase.insertQueueEntry(db, operation: operation, entityType: entityType, entityId: entityId, payload: payload, at: LocalNoteDatabase.milliseconds(Kit.now))
            try db.execute(
                sql: "UPDATE syncQueue SET status = ?, retryCount = ?, lastError = ?, lastAttemptAt = ?, blockedAt = ? WHERE id = last_insert_rowid()",
                arguments: [
                    status, retryCount, lastError, lastAttemptAt.map(LocalNoteDatabase.milliseconds),
                    status == "blocked" ? LocalNoteDatabase.milliseconds(Date()) : nil,
                ]
            )
        }
    }

    /// Marks matching entries blocked, as five failures would.
    func block(where condition: String, lastError: String = "[42501] Fake refusal") throws {
        try store.queue.write { db in
            try db.execute(
                sql: "UPDATE syncQueue SET status = 'blocked', retryCount = 5, lastError = ?, blockedAt = ? WHERE \(condition)",
                arguments: [lastError, LocalNoteDatabase.milliseconds(Date())]
            )
        }
    }
}
