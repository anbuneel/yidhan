import CryptoKit
import Foundation
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

/// Writes `swift-server-rows.json`: the `notes` rows the iOS sync writes left on the fake
/// server, as PostgREST would return them, for the web to open.
/// `src/lib/__tests__/swiftServerRows.test.ts` reads each with the web's own server-row
/// path (`isLaunchEncryptedDbNote`, then `decryptNoteFromServer`) and checks the
/// timestamps the insert mapping sent.
///
/// `swift-stored-rows.json` (167-6) already covers the ciphertext of a queued payload.
/// This covers what the transport adds: `created_at` and `display_updated_at` from the
/// local row, an update over a filtered version, and a rebuild from local ciphertext.
///
/// Fixed ids, IVs and times, so the file is stable. To rewrite it:
///
///     YIDHAN_WRITE_SWIFT_SERVER_ROWS=1 swift test --filter swiftServerRowsFileIsCurrent
enum SwiftServerRows {
    static let fixturesURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // YidhanStoreTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // YidhanCore
        .deletingLastPathComponent() // ios
        .deletingLastPathComponent() // the repo root
        .appendingPathComponent("tests/contract-fixtures")
        .appendingPathComponent("swift-server-rows.json")

    static let createdId = LowercaseUUID("f0e1d2c3-aaaa-4bbb-8ccc-000000168201")!
    static let updatedId = LowercaseUUID("f0e1d2c3-aaaa-4bbb-8ccc-000000168202")!
    static let rebuiltId = LowercaseUUID("f0e1d2c3-aaaa-4bbb-8ccc-000000168203")!

    static func masterKeyBytes() -> [UInt8] {
        Array(SHA256.hash(data: Data("yidhan-fake-server-rows:k1".utf8))) + Array(SHA256.hash(data: Data("yidhan-fake-server-rows:k2".utf8)))
    }

    static func iv(_ label: String) -> Data {
        Data(SHA256.hash(data: Data("yidhan-fake-server-rows:iv:\(label)".utf8)).prefix(12))
    }

    static func build() async throws -> [String: Any] {
        let h = try await WriteHarness.make()
        h.fake.offset = "+05:30"
        let key = try MasterKey(bytes: masterKeyBytes())
        let user = StoreTestKit.testUser

        func save(_ id: LowercaseUUID, isNew: Bool, title: String, html: String, label: String) throws {
            let note = NoteForEditing(noteId: id, userId: user, title: title, note: StoreTestKit.editable(html), isNew: isNew)
            try h.store.apply(StoreTestKit.write(title, html, for: note, key: key, at: h.clock, iv: iv(label)))
        }

        let created = (title: "Fake created / \"q\" caf\u{E9}", content: "<p>Fake \u{1F600} <strong>bold</strong></p>")
        try save(createdId, isNew: true, title: created.title, html: created.content, label: "created")

        let updated = (title: "Fake updated", content: "<ul><li><p>Fake \u{BA4}\u{BAE}\u{BBF}\u{BB4}\u{BCD}</p></li></ul>")
        try save(updatedId, isNew: true, title: "", html: "<p>first</p>", label: "updated-0")

        let rebuilt = (title: "Fake rebuilt", content: "<h2>Fake</h2><p>rebuilt</p>")
        try save(rebuiltId, isNew: true, title: "", html: "<p>first</p>", label: "rebuilt-0")
        try await h.runDrain(concurrency: 1)

        h.clock = h.clock.addingTimeInterval(60)
        try save(updatedId, isNew: false, title: updated.title, html: updated.content, label: "updated-1")
        h.fake.otherDeviceDeletes(rebuiltId.value)
        try save(rebuiltId, isNew: false, title: rebuilt.title, html: rebuilt.content, label: "rebuilt-1")
        let result = try await h.runDrain(concurrency: 1)
        #expect(result.processed == 2)
        #expect(h.fake.violations.isEmpty)

        func row(_ id: LowercaseUUID, _ text: (title: String, content: String)) throws -> [String: Any] {
            var object = try #require(h.fake.note(id.value)).json
            object["expect"] = ["title": text.title, "content": text.content]
            return object
        }
        return [
            "userId": user.value,
            "masterKeyHex": masterKeyBytes().map { String(format: "%02x", $0) }.joined(),
            "notes": [
                try row(createdId, created),
                try row(updatedId, updated),
                try row(rebuiltId, rebuilt),
            ],
        ]
    }

    static func serialize(_ object: Any) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        data.append(UInt8(ascii: "\n"))
        return data
    }
}

@Suite("Swift server rows for the web")
struct SwiftServerRowsTests {
    @Test func swiftServerRowsFileIsCurrent() async throws {
        let fresh = try SwiftServerRows.serialize(await SwiftServerRows.build())
        if ProcessInfo.processInfo.environment["YIDHAN_WRITE_SWIFT_SERVER_ROWS"] == "1" {
            try fresh.write(to: SwiftServerRows.fixturesURL)
            print("Wrote \(SwiftServerRows.fixturesURL.path)")
            return
        }
        let committed = try JSONSerialization.jsonObject(with: Data(contentsOf: SwiftServerRows.fixturesURL))
        let same = try SwiftServerRows.serialize(committed) == SwiftServerRows.serialize(JSONSerialization.jsonObject(with: fresh))
        #expect(same, "swift-server-rows.json is stale. Run: YIDHAN_WRITE_SWIFT_SERVER_ROWS=1 swift test --filter swiftServerRowsFileIsCurrent")
    }

    @Test func theFileHoldsNoPlaintextOutsideTheExpectations() throws {
        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: SwiftServerRows.fixturesURL)) as? [String: Any])
        let notes = try #require(object["notes"] as? [[String: Any]])
        #expect(notes.count == 3)
        for note in notes {
            var stored = note
            stored["expect"] = nil
            let text = String(decoding: try JSONSerialization.data(withJSONObject: stored), as: UTF8.self)
            #expect(!text.contains("Fake"))
            #expect(stored["title"] as? String == "")
            #expect(stored["content"] as? String == "")
        }
    }
}
