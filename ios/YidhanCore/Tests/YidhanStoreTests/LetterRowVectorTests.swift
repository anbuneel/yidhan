import Foundation
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// 172-3: letters the phone made, for the web to open.
//
// `tests/contract-fixtures/swift-letter-rows.json` holds letters as the fake server's `note_shares`
// table held them after the real `LetterSheetModel` and `SupabaseLetterServer` made
// them, with the link the sheet showed and the note they were made from. The Vitest
// file `src/components/SwiftLetterRows.test.tsx` opens each one with the web's own
// link parser, decryption and letter page.
//
// The letters use the system random source, so the file is not byte-stable. Rewrite it
// with `YIDHAN_WRITE_LETTER_ROWS=1 swift test --filter LetterRowVectorTests`. Without the
// variable, this test checks that the committed file still opens here.

private let fileURL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent() // YidhanStoreTests
    .deletingLastPathComponent() // Tests
    .deletingLastPathComponent() // YidhanCore
    .deletingLastPathComponent() // ios
    .deletingLastPathComponent() // the repo root
    .appendingPathComponent("tests/contract-fixtures/swift-letter-rows.json")

@MainActor
@Suite("Swift letter rows", .serialized)
struct LetterRowVectorTests {
    struct Case {
        let name: String
        let title: String
        let html: String
        let includesTitle: Bool
        let reshare: Bool
    }

    static let cases = [
        Case(name: "tags-and-blocks", title: LetterKit.title, html: LetterKit.html, includesTitle: false, reshare: false),
        Case(
            name: "slug-quote-code-reshared",
            title: "Fake Quiet Notes: “quotes”, emoji 🌿 and 日本語",
            html: "<blockquote><p>Fake quoted line</p></blockquote><pre><code>fake &lt;code&gt; line</code></pre><ol><li><p>Fake first</p></li><li><p>Fake second</p></li></ol><hr><p>Fake end, with a \"quote\" and a tab\tinside.</p>",
            includesTitle: true,
            reshare: true
        ),
    ]

    func build() async throws -> JSONValue {
        var letters: [JSONValue] = []
        for item in Self.cases {
            let harness = try await HostHarness()
            let noteId = try await harness.syncedNoteWithTags(title: item.title, html: item.html)
            let model = try harness.letterModel(noteId)
            await model.load()
            model.includesTitle = item.includesTitle
            await model.create()
            var oldToken: String?
            if item.reshare {
                oldToken = try ShownLink(try #require(model.link)).token.value
                await model.create()
            }
            let link = try #require(model.link)
            let row = try #require(harness.fake.shares.row(noteId: noteId.value))
            var object: [String: JSONValue] = [
                "name": .string(item.name),
                "link": .string(link),
                "row": .object([
                    "share_token": .string(row.token),
                    "encrypted_payload": .string(row.payload),
                    "iv": .string(row.iv),
                    "encryption_version": .integer(row.version),
                    "expires_at": .string(row.expiresAt),
                    "revoked_at": row.revokedAt.map(JSONValue.string) ?? .null,
                ]),
                "note": .object([
                    "title": .string(item.title),
                    "content": .string(item.html),
                    "tags": .array([
                        .object(["name": .string("letters"), "color": .string("plum")]),
                        .object(["name": .string("quiet"), "color": .string("sage")]),
                    ]),
                ]),
            ]
            if let oldToken { object["oldToken"] = .string(oldToken) }
            letters.append(.object(object))
            model.close()
        }
        return .object([
            "about": .string("Letters as the fake server's note_shares table held them after the iOS LetterSheetModel and SupabaseLetterServer made them (172-3), with the link the sheet showed. Every value is fake. Written by LetterRowVectorTests.swift."),
            "letters": .array(letters),
        ])
    }

    @Test func theCommittedFileOpensInSwift() async throws {
        if ProcessInfo.processInfo.environment["YIDHAN_WRITE_LETTER_ROWS"] == "1" {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            var data = try encoder.encode(try await build())
            data.append(0x0A)
            try data.write(to: fileURL)
        }
        let file = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: fileURL))
        guard case .array(let letters)? = file.objectValue?["letters"] else {
            Issue.record("no letters")
            return
        }
        #expect(letters.compactMap { $0.objectValue?["name"]?.stringValue } == Self.cases.map(\.name))
        for entry in letters {
            try Self.check(entry)
        }
    }

    @Test func aFreshBuildOpensTheSameWay() async throws {
        guard case .array(let letters)? = try await build().objectValue?["letters"] else {
            Issue.record("no letters")
            return
        }
        #expect(letters.count == Self.cases.count)
        for entry in letters {
            try Self.check(entry)
        }
    }

    static func check(_ entry: JSONValue) throws {
        let object = try #require(entry.objectValue)
        let row = try #require(object["row"]?.objectValue)
        let note = try #require(object["note"]?.objectValue)
        let shown = try ShownLink(try #require(object["link"]?.stringValue))
        #expect(shown.token.value == row["share_token"]?.stringValue)
        let sealed = EncryptedLetter(
            ciphertext: try #require(row["encrypted_payload"]?.stringValue),
            iv: try #require(row["iv"]?.stringValue),
            version: 1
        )
        let payload = try LetterCipher.decrypt(sealed, token: shown.token, key: shown.key)
        #expect(payload.title == note["title"]?.stringValue)
        #expect(payload.content == note["content"]?.stringValue)
        if let old = object["oldToken"]?.stringValue {
            #expect(old != shown.token.value)
            #expect(throws: LetterCipher.Failure.didNotDecrypt) { try LetterCipher.decrypt(sealed, token: LetterToken(old)!, key: shown.key) }
        }
    }
}
