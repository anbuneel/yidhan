import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// Shared by the 173-1 restore tests: `BackupRestorer` over the real session, store,
// transport and `SupabaseNoteWriteServer`, against `FakeWriteServer`. Most tests swap the
// Argon2id open for a cheap one that reads a payload straight; the few that need the real
// open use the web's own backup in `web-backup-restore.json`. Every id, title, tag and
// passphrase here is made up.

enum RestoreKit {
    struct WebNote: Decodable {
        let title: String
        let content: String
        let tags: [String]
        let pinned: Bool
        let createdAt: String
        let updatedAt: String
    }

    struct WebTag: Decodable {
        let name: String
        let color: String
    }

    struct WebBackup: Decodable {
        let passphrase: String
        let fileText: String
        let notes: [WebNote]
        let tags: [WebTag]
    }

    private struct Fixture: Decodable {
        let now: String
        let backup: WebBackup
    }

    private static let fixture: Fixture = {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // YidhanStoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // YidhanCore
            .deletingLastPathComponent() // ios
            .deletingLastPathComponent() // the repo root
            .appendingPathComponent("tests/contract-fixtures/web-backup-restore.json")
        return try! JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }()

    /// A `.yidhan` file the web sealed, what the web stores for it, and its passphrase.
    static var web: WebBackup { fixture.backup }
    static var webFile: Data { Data(fixture.backup.fileText.utf8) }
    /// The time the web fixture was read at: dates it could not use become this.
    static var webNow: Date { date(fixture.now) }

    static func date(_ text: String) -> Date {
        Date(timeIntervalSince1970: TimeInterval(JSDateParser.parse(text)!) / 1000)
    }

    /// A v2 payload with `count` notes, each tagged with `tags`.
    static func payload(count: Int = 2, title: String = "Fake restored", tags: [String] = ["Fake tag"]) -> Data {
        let notes = (0..<count).map { index -> [String: Any] in
            [
                "title": "\(title) \(index)", "content": "<p>Fake restored words \(index)</p>", "tags": tags,
                "pinned": index == 0, "createdAt": "2026-10-01T08:00:00.000Z", "updatedAt": "2026-10-02T08:00:00.000Z",
            ]
        }
        let object: [String: Any] = [
            "version": 2, "exportedAt": "2026-12-01T08:00:00.000Z",
            "notes": notes, "tags": tags.map { ["name": $0, "color": "sage"] },
        ]
        return try! JSONSerialization.data(withJSONObject: object)
    }

    /// An open that reads `payload` without Argon2id. "wrong" is a wrong passphrase.
    static func cheapOpen(_ payload: Data) -> BackupRestorer.Open {
        { _, passphrase, now in
            if passphrase == "wrong" { throw EncryptedBackup.Failure.wrongPassphrase }
            return try BackupRestorePlan.read(payload: payload, now: now)
        }
    }

    static let realPrepare: BackupRestorer.Prepare = { plan, userId, keys in
        try PreparedRestore.prepare(plan, userId: userId, keys: keys)
    }
}

/// Holds the work of one step until the test lets it go. The wait is long on purpose: CI
/// machines are slow, and a hang should fail, not pass.
final class RestoreGate: @unchecked Sendable {
    private let arrived = DispatchSemaphore(value: 0)
    private let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var arrivals = 0

    func pass() {
        lock.withLock { arrivals += 1 }
        arrived.signal()
        _ = release.wait(timeout: .now() + 60)
    }

    func untilArrived() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                _ = self.arrived.wait(timeout: .now() + 60)
                continuation.resume()
            }
        }
    }

    func open() { release.signal() }
    var count: Int { lock.withLock { arrivals } }
}

@MainActor
extension HostHarness {
    /// A restorer for the open session, watching the key holder as the app's does.
    func restorer(
        payload: Data = RestoreKit.payload(),
        now: Date = Kit.now,
        open: BackupRestorer.Open? = nil,
        prepare: BackupRestorer.Prepare? = nil
    ) -> BackupRestorer {
        BackupRestorer(
            session: session,
            keys: { [holder] in holder.keys },
            keyHolder: holder,
            now: { now },
            open: open ?? RestoreKit.cheapOpen(payload),
            prepare: prepare ?? RestoreKit.realPrepare
        )
    }

    /// Everything a restore could have written: notes, tags, links and the queue.
    func snapshot() throws -> RestoreSnapshot {
        try store.queue.read { db in
            RestoreSnapshot(
                notes: try Row.fetchAll(db, sql: "SELECT * FROM notes ORDER BY id"),
                tags: try Row.fetchAll(db, sql: "SELECT * FROM tags ORDER BY id"),
                links: try Row.fetchAll(db, sql: "SELECT * FROM noteTags ORDER BY noteId, tagId"),
                queue: try Row.fetchAll(db, sql: "SELECT * FROM syncQueue ORDER BY id")
            )
        }
    }

    /// Runs a restore through to `.review` with the cheap open.
    func reviewed(_ restorer: BackupRestorer, passphrase: String = "fake backup passphrase 1") async {
        restorer.choose(fileName: "fake.yidhan", data: RestoreKit.webFile)
        restorer.open(passphrase: passphrase)
        await restorer.waitForRun()
    }
}

struct RestoreSnapshot: Equatable {
    let notes: [Row]
    let tags: [Row]
    let links: [Row]
    let queue: [Row]
}

extension BackupRestorer.State {
    var failure: String? {
        if case .failed(let message) = self { return message }
        return nil
    }

    var isReview: Bool {
        if case .review = self { return true }
        return false
    }
}
