import CryptoKit
import Foundation
import Testing
@testable import YidhanCore
@testable import YidhanStore

/// Writes `swift-stored-rows.json`: note rows and queue entries as the iOS store holds
/// them, for the web to open. `src/lib/__tests__/swiftStoredRows.test.ts` puts each row
/// in the web's own IndexedDB and reads it back with `fetchDecryptedNotes`
/// (`src/services/encryptedNotes.ts`), decrypts each queue payload the way the web
/// decrypts a server row, and checks every content hash.
///
/// Built through the real pipeline and the real GRDB store, with fixed IVs and times so
/// the file is stable. To rewrite it:
///
///     YIDHAN_WRITE_SWIFT_STORED_ROWS=1 swift test --filter swiftStoredRowsFileIsCurrent
enum SwiftStoredRows {
    static let fixturesURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // YidhanStoreTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // YidhanCore
        .deletingLastPathComponent() // ios
        .deletingLastPathComponent() // the repo root
        .appendingPathComponent("tests/contract-fixtures")
        .appendingPathComponent("swift-stored-rows.json")

    static let userId = LowercaseUUID("0a0b0c0d-1111-4222-8333-0000000167a6")!
    static let createdId = LowercaseUUID("f0e1d2c3-aaaa-4bbb-8ccc-000000167601")!
    static let editedId = LowercaseUUID("f0e1d2c3-aaaa-4bbb-8ccc-000000167602")!

    static func masterKeyBytes() -> [UInt8] {
        Array(SHA256.hash(data: Data("yidhan-fake-stored-rows:k1".utf8))) + Array(SHA256.hash(data: Data("yidhan-fake-stored-rows:k2".utf8)))
    }

    static func iv(_ label: String) -> Data {
        Data(SHA256.hash(data: Data("yidhan-fake-stored-rows:iv:\(label)".utf8)).prefix(12))
    }

    static func build() throws -> [String: Any] {
        let directory = StoreTestKit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LocalNoteDatabase.open(userId: userId, testAccount: TestAccountSetting(userId: userId), directory: directory)
        let key = try MasterKey(bytes: masterKeyBytes())
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        // A new note, saved once: a pending row and a create.
        let created = NoteForEditing(noteId: createdId, userId: userId, title: "", note: StoreTestKit.editable(""), isNew: true)
        let createdText = (title: "Fake title / \"quotes\" \\ caf\u{E9}", content: "<h1>Fake</h1><p>caf\u{E9} &amp; <strong>bold</strong> <em>it</em> \u{1F600}<br>line</p><p></p>")
        try store.apply(StoreTestKit.write(createdText.title, createdText.content, for: created, key: key, at: t0, iv: iv("created")))

        // A new note saved three times: a create, then one update after compaction.
        let edited = NoteForEditing(noteId: editedId, userId: userId, title: "", note: StoreTestKit.editable(""), isNew: true)
        let versions = [
            (title: "", content: "<p>first</p>"),
            (title: "Fake edited", content: "<p>second</p>"),
            (title: "  Fake edited  ", content: "<ul><li><p>third \u{BA4}\u{BAE}\u{BBF}\u{BB4}\u{BCD}</p></li></ul><ol><li><p>two</p></li></ol><h2>h&nbsp;two</h2><p></p>"),
        ]
        for (index, version) in versions.enumerated() {
            try store.apply(StoreTestKit.write(version.title, version.content, for: edited, key: key, at: t0.addingTimeInterval(Double(index + 1)), iv: iv("edited-\(index)")))
        }

        func rowObject(_ id: LowercaseUUID, title: String, content: String) throws -> [String: Any] {
            let row = try #require(try store.note(id: id))
            return [
                "id": row.id,
                "userId": row.userId,
                "pinned": row.pinned,
                "deletedAt": NSNull(),
                "createdAt": row.createdAt,
                "updatedAt": row.updatedAt,
                "syncStatus": row.syncStatus,
                "lastSyncedAt": NSNull(),
                "serverUpdatedAt": NSNull(),
                "localUpdatedAt": row.localUpdatedAt,
                "encryptedPayload": row.encryptedPayload,
                "encryptionIv": row.encryptionIv,
                "encryptionVersion": row.encryptionVersion,
                "contentHash": row.contentHash,
                "confirmedContentHash": NSNull(),
                "expect": ["title": title, "content": content],
            ]
        }

        // Each queue entry with the text its payload must open to. The trimmed title is
        // what was encrypted.
        let expectations: [String: [String: String]] = [
            "\(createdId.value):create": ["title": createdText.title, "content": createdText.content],
            "\(editedId.value):create": ["title": versions[0].title, "content": versions[0].content],
            "\(editedId.value):update": ["title": "Fake edited", "content": versions[2].content],
        ]
        let queue: [[String: Any]] = try store.queueEntries().map { entry in
            [
                "operation": entry.operation,
                "entityType": entry.entityType,
                "entityId": entry.entityId,
                "payload": try JSONSerialization.jsonObject(with: Data(entry.payload.utf8)),
                "createdAt": entry.createdAt,
                "retryCount": entry.retryCount,
                "status": entry.status,
                "expect": try #require(expectations["\(entry.entityId):\(entry.operation)"]),
            ]
        }

        return [
            "about": [
                "Written by ios/YidhanCore/Tests/YidhanStoreTests/SwiftStoredRowsTests.swift through the iOS save pipeline and GRDB store.",
                "Read by src/lib/__tests__/swiftStoredRows.test.ts with the web's encryptedNotes.ts.",
                "Rewrite with: YIDHAN_WRITE_SWIFT_STORED_ROWS=1 swift test --filter swiftStoredRowsFileIsCurrent",
                "Every key, IV, id and note text in this file is fake.",
            ],
            "userId": userId.value,
            "masterKeyHex": masterKeyBytes().map { String(format: "%02x", $0) }.joined(),
            "notes": [
                try rowObject(createdId, title: createdText.title, content: createdText.content),
                try rowObject(editedId, title: "Fake edited", content: versions[2].content),
            ],
            "syncQueue": queue,
        ]
    }

    static func serialize(_ object: Any) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        data.append(UInt8(ascii: "\n"))
        return data
    }
}

@Suite("Swift stored rows for the web")
struct SwiftStoredRowsTests {
    @Test func swiftStoredRowsFileIsCurrent() throws {
        let fresh = try SwiftStoredRows.serialize(SwiftStoredRows.build())
        if ProcessInfo.processInfo.environment["YIDHAN_WRITE_SWIFT_STORED_ROWS"] == "1" {
            try fresh.write(to: SwiftStoredRows.fixturesURL)
            print("Wrote \(SwiftStoredRows.fixturesURL.path)")
            return
        }
        let committed = try JSONSerialization.jsonObject(with: Data(contentsOf: SwiftStoredRows.fixturesURL))
        let same = try SwiftStoredRows.serialize(committed) == SwiftStoredRows.serialize(JSONSerialization.jsonObject(with: fresh))
        #expect(same, "swift-stored-rows.json is stale. Run: YIDHAN_WRITE_SWIFT_STORED_ROWS=1 swift test --filter swiftStoredRowsFileIsCurrent")
    }

    @Test func theFileHoldsNoPlaintextOutsideTheExpectations() throws {
        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: SwiftStoredRows.fixturesURL)) as? [String: Any])
        let notes = try #require(object["notes"] as? [[String: Any]])
        let queue = try #require(object["syncQueue"] as? [[String: Any]])
        #expect(notes.count == 2)
        #expect(queue.map { $0["operation"] as? String } == ["create", "create", "update"])
        for note in notes {
            var stored = note
            stored["expect"] = nil
            let text = String(decoding: try JSONSerialization.data(withJSONObject: stored), as: UTF8.self)
            #expect(!text.contains("Fake"))
        }
        for entry in queue {
            let payload = try #require(entry["payload"] as? [String: Any])
            #expect(payload["title"] as? String == "")
            #expect(payload["content"] as? String == "")
        }
    }
}
