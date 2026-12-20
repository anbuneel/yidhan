import Foundation
import Testing
@testable import YidhanCore

/// Writes `swift-markdown-account-exports.json`: Markdown exports and account exports the
/// Swift code wrote, for the web to read. Two Vitest files read it:
///
/// - `src/utils/swiftMarkdownImport.test.ts`: each Markdown file is the text the web's
///   own `downloadMarkdownZip` writes for the same notes, and the web's import
///   (`parseMultiNoteMarkdown`, then `markdownToHtml` and `sanitizeHtml`) gives back each
///   note's title, tags and sanitized body.
/// - `src/utils/swiftAccountExport.test.ts`: each account file is the text the web's own
///   `exportFullAccountData` writes for the same notes, tags, share links and profile,
///   and `parseImportedJSON` accepts it.
///
/// The file is committed. `swiftMarkdownAccountExportsAreCurrent` fails when it no longer
/// matches what this code writes. To rewrite it:
///
///     YIDHAN_WRITE_SWIFT_EXPORTS=1 swift test --filter swiftMarkdownAccountExportsAreCurrent
///
/// Every note, tag, email and token is made up.
enum SwiftMarkdownAccountFixtures {
    static let url = Fixtures.directory.appendingPathComponent("swift-markdown-account-exports.json")
    static let created = Date(timeIntervalSince1970: 1_790_000_000.123)
    static let updated = Date(timeIntervalSince1970: 1_795_000_000.987)

    static func note(_ n: Int, _ title: String, _ content: String, pinned: Bool = false, tags: [LibraryTag] = []) -> LibraryNote {
        ExportKit.note(n, title: title, content: content, pinned: pinned, tags: tags, created: created, updated: updated)
    }

    static let work = ExportKit.tag("d0000000-0000-4000-8000-000000000001", "work", color: "sage")
    static let home = ExportKit.tag("d0000000-0000-4000-8000-000000000002", "home", color: nil)
    static let cafe = ExportKit.tag("d0000000-0000-4000-8000-000000000003", "caf\u{E9}-\u{1F331}", color: "plum")
    static let cafeDecomposed = ExportKit.tag("d0000000-0000-4000-8000-000000000004", "cafe\u{301}", color: "ocean")

    // MARK: Markdown

    struct MarkdownCase {
        let name: String
        let about: String
        let notes: [LibraryNote]
        var maxBytes = MarkdownExporter.maxBytes
    }

    static let markdownCases: [MarkdownCase] = {
        let small = MarkdownCase(name: "small", about: "Three notes, tags, a pinned note, an untitled note, and a locked note that is left out.", notes: [
            note(1, "A made-up shopping list", "<ul><li><p>Bread</p></li><li><p>Tea</p></li></ul>", tags: [home]),
            note(2, "", "<p>An untitled made-up note.</p>"),
            ExportKit.locked(3),
            note(4, "Pinned made-up plan", "<h2>Plan</h2><p>Step <strong>one</strong>.</p>", pinned: true, tags: [work, home]),
        ])
        let titles = [
            "../../etc/passwd",
            "a/b\\c:d*e?f\"g<h>i|j",
            "# *Markdown* _title_ `x` [y](z)",
            "Controls \u{01}\u{1F} and delete \u{7F} and tab\there",
            "Composed caf\u{E9}",
            "Decomposed cafe\u{301}",
            "   Padded   ",
            "Emoji \u{1F44D}\u{1F3FD} \u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} \u{1F1EE}\u{1F1F3}",
            "\u{5E9}\u{5DC}\u{5D5}\u{5DD} \u{BAE}\u{BBF}\u{BA4}\u{BCD}\u{BA4}\u{BBF}\u{BB1}\u{BA9}\u{BCD}",
            "No-break\u{A0}space",
            "---",
        ]
        let titled = MarkdownCase(
            name: "titles",
            about: "Titles with characters special in Markdown or in file names, composed and decomposed text, and tags in both forms.",
            notes: titles.enumerated().map { index, title in
                note(index + 1, title, "<p>Body \(index + 1).</p>", tags: index == 4 ? [cafe] : index == 5 ? [cafeDecomposed] : [])
            }
        )
        var corpusNotes: [LibraryNote] = []
        var seen: Set<String> = []
        for entry in WebNoteCorpus.loaded.cases {
            for html in [entry.stored, entry.storedAfterEdit].compactMap({ $0 }) where seen.insert(html).inserted {
                corpusNotes.append(note(100 + corpusNotes.count, "Corpus \(entry.name)", html, tags: corpusNotes.count.isMultiple(of: 7) ? [work] : []))
            }
        }
        let corpus = MarkdownCase(name: "corpus", about: "Each stored form in web-note-html.json, before and after its edit, as a body.", notes: corpusNotes)
        let split = MarkdownCase(
            name: "split",
            about: "Six notes with a 300-byte limit: split into parts, each a file the web imports on its own.",
            notes: (1...6).map { note($0, "Split note \($0)", "<p>Made-up body \($0) with <strong>a mark</strong>.</p>", tags: [work]) },
            maxBytes: 300
        )
        return [small, titled, corpus, split]
    }()

    static func markdownExport(_ testCase: MarkdownCase) throws -> LibraryExport {
        try MarkdownExporter.export(testCase.notes, exportedAt: ExportKit.exportedAt, timeZone: ExportKit.utc, maxBytes: testCase.maxBytes, isCancelled: { false })
    }

    // MARK: Account

    struct AccountCase {
        let name: String
        let about: String
        let notes: [LibraryNote]
        let account: AccountExportDetails
    }

    static let accountCases: [AccountCase] = {
        let unused = ExportKit.tag("d0000000-0000-4000-8000-000000000005", "Unused made-up tag", color: "stone")
        let localOnly = ExportKit.tag("d0000000-0000-4000-8000-000000000006", "made on the phone", color: "rose")
        let notes = [
            note(1, "A made-up shopping list", "<ul><li><p>Bread</p></li><li><p>Tea</p></li></ul>", tags: [home]),
            note(2, "", "<p>An untitled made-up note.</p>"),
            ExportKit.locked(3),
            note(4, "Pinned \"plan\" / caf\u{E9}", "<h2>Plan</h2><p>Step <strong>one</strong>.</p>", pinned: true, tags: [work, home, localOnly]),
        ]
        let full = AccountCase(
            name: "full",
            about: "A profile with a name, every account tag (one on no note, one only on this phone), and share links: to a note, to an untitled note, to a locked note, and to a note not in the library.",
            notes: notes,
            account: AccountExportDetails(
                profile: AccountProfile(displayName: "Made-up Pers\u{F6}n \u{1F331}", email: "made-up@example.invalid"),
                tags: [work, home, unused, cafe],
                shareLinks: [
                    AccountShareLink(noteId: ExportKit.id(4).value, token: "ZmFrZS10b2tlbi1vbmU", expiresAt: "2026-12-20T09:00:00.123456+00:00", createdAt: "2026-12-13T09:00:00.123456+00:00"),
                    AccountShareLink(noteId: ExportKit.id(2).value, token: "ZmFrZS10b2tlbi10d28", expiresAt: nil, createdAt: "2026-12-12T09:00:00+00:00"),
                    AccountShareLink(noteId: ExportKit.id(3).value, token: "ZmFrZS10b2tlbi10aHJlZQ", expiresAt: "2026-11-01T00:00:00+00:00", createdAt: "2026-10-25T00:00:00+00:00"),
                    AccountShareLink(noteId: "b0000000-0000-4000-8000-000000000999", token: "ZmFrZS10b2tlbi1mb3Vy", expiresAt: "2027-01-01T00:00:00+00:00", createdAt: "2026-10-01T00:00:00+00:00"),
                ]
            )
        )
        let bare = AccountCase(
            name: "bare",
            about: "No display name, no email, no tags, no share links.",
            notes: [note(1, "Only note", "<p>Only.</p>")],
            account: AccountExportDetails(profile: AccountProfile(displayName: nil, email: ""), tags: [], shareLinks: [])
        )
        let empty = AccountCase(
            name: "empty",
            about: "No notes: the profile, an account tag and an empty note list, as the web writes for an account with none.",
            notes: [],
            account: AccountExportDetails(profile: AccountProfile(displayName: "Made-up Empty", email: "empty@example.invalid"), tags: [unused], shareLinks: [])
        )
        let onlyLocked = AccountCase(
            name: "only-locked",
            about: "Every note locked: none is written, and a share link to a locked note is \"Untitled\".",
            notes: [ExportKit.locked(1), ExportKit.locked(2)],
            account: AccountExportDetails(
                profile: AccountProfile(displayName: nil, email: "locked@example.invalid"),
                tags: [work],
                shareLinks: [AccountShareLink(noteId: ExportKit.id(2).value, token: "ZmFrZS10b2tlbi1maXZl", expiresAt: nil, createdAt: "2026-12-14T09:00:00+00:00")]
            )
        )
        return [full, bare, empty, onlyLocked]
    }()

    static func accountExport(_ testCase: AccountCase) throws -> LibraryExport {
        try AccountExportWriter.write(testCase.notes, account: testCase.account, exportedAt: ExportKit.exportedAt, timeZone: ExportKit.utc, isCancelled: { false })
    }

    // MARK: File

    static func serialize() throws -> String {
        let json = SwiftExportFixtures.json
        var out = "{\n  \"about\": [\n"
        out += "    \(json("Written by the Swift tests. Do not edit: run YIDHAN_WRITE_SWIFT_EXPORTS=1 swift test --filter swiftMarkdownAccountExportsAreCurrent")),\n"
        out += "    \(json("Every note, tag, email and token is made up."))\n"
        out += "  ],\n"
        out += "  \"exportedAt\": \(json(WebTimestamp.string(ExportKit.exportedAt))),\n"
        out += "  \"markdown\": [\n"
        out += try markdownCases.map { testCase in
            let export = try markdownExport(testCase)
            var text = "    {\n      \"name\": \(json(testCase.name)),\n      \"about\": \(json(testCase.about)),\n"
            text += "      \"maxBytes\": \(testCase.maxBytes),\n      \"lockedCount\": \(export.lockedCount),\n"
            text += "      \"notes\": [\n" + testCase.notes.map(noteJSON).joined(separator: ",\n") + "\n      ],\n"
            text += "      \"files\": [\n" + export.files.map { file in
                "        { \"name\": \(json(file.name)), \"noteCount\": \(file.noteCount), \"byteCount\": \(file.data.count), \"text\": \(json(String(decoding: file.data, as: UTF8.self))) }"
            }.joined(separator: ",\n") + "\n      ]\n    }"
            return text
        }.joined(separator: ",\n")
        out += "\n  ],\n  \"account\": [\n"
        out += try accountCases.map { testCase in
            let export = try accountExport(testCase)
            let account = testCase.account
            var text = "    {\n      \"name\": \(json(testCase.name)),\n      \"about\": \(json(testCase.about)),\n"
            text += "      \"notes\": [\n" + testCase.notes.map(noteJSON).joined(separator: ",\n") + "\n      ],\n"
            text += "      \"profile\": { \"displayName\": \(account.profile.displayName.map(json) ?? "null"), \"email\": \(json(account.profile.email)) },\n"
            let written = AccountExportWriter.tags(account.tags, testCase.notes.filter { !$0.decryptionFailed })
            text += "      \"tags\": [" + written.map { "{ \"name\": \(json($0.name)), \"color\": \(json($0.color ?? "stone")) }" }.joined(separator: ", ") + "],\n"
            text += "      \"shareLinks\": [\n" + account.shareLinks.map { link in
                "        { \"noteId\": \(json(link.noteId)), \"token\": \(json(link.token)), \"expiresAt\": \(link.expiresAt.map(json) ?? "null"), \"createdAt\": \(json(link.createdAt)) }"
            }.joined(separator: ",\n") + "\n      ],\n"
            text += "      \"files\": [\n" + export.files.map { file in
                "        { \"name\": \(json(file.name)), \"noteCount\": \(file.noteCount), \"byteCount\": \(file.data.count), \"text\": \(json(String(decoding: file.data, as: UTF8.self))) }"
            }.joined(separator: ",\n") + "\n      ]\n    }"
            return text
        }.joined(separator: ",\n")
        out += "\n  ]\n}\n"
        return out
    }

    static func noteJSON(_ note: LibraryNote) -> String {
        let json = SwiftExportFixtures.json
        let tags = "[" + note.tags.map { json($0.name) }.joined(separator: ", ") + "]"
        return "        { \"id\": \(json(note.id.value)), \"title\": \(json(note.title)), \"content\": \(json(note.content)), \"tags\": \(tags), \"pinned\": \(note.pinned), \"decryptionFailed\": \(note.decryptionFailed), \"createdAt\": \(json(WebTimestamp.string(note.createdAt!))), \"updatedAt\": \(json(WebTimestamp.string(note.updatedAt!))) }"
    }
}

@Suite("Export: Swift-written Markdown and account files for the web") struct SwiftMarkdownAccountFixtureTests {
    @Test func swiftMarkdownAccountExportsAreCurrent() throws {
        let fresh = try SwiftMarkdownAccountFixtures.serialize()
        if ProcessInfo.processInfo.environment["YIDHAN_WRITE_SWIFT_EXPORTS"] == "1" {
            try Data(fresh.utf8).write(to: SwiftMarkdownAccountFixtures.url)
            return
        }
        let committed = try String(contentsOf: SwiftMarkdownAccountFixtures.url, encoding: .utf8)
        #expect(committed == fresh, "swift-markdown-account-exports.json is stale. Run: YIDHAN_WRITE_SWIFT_EXPORTS=1 swift test --filter swiftMarkdownAccountExportsAreCurrent")
    }

    @Test func theCasesSitWhereTheyShould() throws {
        let cases = Dictionary(uniqueKeysWithValues: try SwiftMarkdownAccountFixtures.markdownCases.map { ($0.name, try SwiftMarkdownAccountFixtures.markdownExport($0)) })
        #expect(cases["small"]?.lockedCount == 1)
        #expect(cases["small"]?.files.count == 1)
        let split = try #require(cases["split"])
        #expect(split.files.count > 1)
        #expect(split.files.allSatisfy { $0.data.count <= 300 })
        #expect(split.files.map(\.noteCount).reduce(0, +) == 6)
        #expect((cases["corpus"]?.noteCount ?? 0) > 700)
        let full = try SwiftMarkdownAccountFixtures.accountExport(SwiftMarkdownAccountFixtures.accountCases[0])
        #expect(full.lockedCount == 1)
        #expect(full.files.count == 1)
    }
}
