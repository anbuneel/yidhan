import Foundation
import Testing
@testable import YidhanCore

/// Writes `swift-backup-files.json`: `.yidhan` backups the phone's writer made, for the
/// web's restore to read. `src/utils/swiftBackupImport.test.ts` opens each with
/// `openEncryptedBackup`, checks it against the import screen's limits, reads it with
/// `parseImportedJSON` and checks the notes and tags it gives back.
///
/// Sealed with fixed fake salts and IVs and a fixed time, so the file is the same on
/// every run. `swiftBackupFilesAreCurrent` fails when it no longer matches what this code
/// writes. To rewrite it:
///
///     YIDHAN_WRITE_SWIFT_BACKUPS=1 swift test --filter swiftBackupFilesAreCurrent
///
/// Every note, tag and passphrase is made up.
enum SwiftBackupFixtures {
    static let url = Fixtures.directory.appendingPathComponent("swift-backup-files.json")

    struct Case {
        let name: String
        let about: String
        let passphrase: String
        let notes: [LibraryNote]
        let limits: AccountBackupWriter.Limits
    }

    static let cases: [Case] = {
        let created = Date(timeIntervalSince1970: 1_790_000_000.123)
        let updated = Date(timeIntervalSince1970: 1_795_000_000.987)
        func note(_ n: Int, _ title: String, _ content: String, pinned: Bool = false, tags: [LibraryTag] = []) -> LibraryNote {
            ExportKit.note(n, title: title, content: content, pinned: pinned, tags: tags, created: created, updated: updated)
        }
        let work = ExportKit.tag("d0000000-0000-4000-8000-000000000001", "work", color: "sage")
        let home = ExportKit.tag("d0000000-0000-4000-8000-000000000002", "home", color: nil)
        let unicodeTag = ExportKit.tag("d0000000-0000-4000-8000-000000000003", "caf\u{E9}-\u{1F331}", color: "plum")
        return [
            Case(
                name: "small",
                about: "Four notes, three tags, one pinned, escapes and non-Latin text, and a locked note left out.",
                passphrase: "\u{BAE}\u{BCA}\u{BB4}\u{BBF} fake swift backup \u{1F511} 7",
                notes: [
                    note(1, "A made-up \"shopping\" list / slash", "<ul><li><p>Bread</p></li><li><p>Tea &amp; milk</p></li></ul>", tags: [home]),
                    note(2, "", "<p>An untitled made-up note.</p>"),
                    ExportKit.locked(3),
                    note(4, "Pinned made-up plan", "<h2>Plan</h2><p>Step <strong>one</strong>.</p>", pinned: true, tags: [work, home]),
                    note(5, "Composed caf\u{E9}, decomposed cafe\u{301}, tab\there", "<p>\u{1F44D}\u{1F3FD} \u{5E9}\u{5DC}\u{5D5}\u{5DD}</p>", tags: [unicodeTag]),
                ],
                limits: .web
            ),
            Case(
                name: "split",
                about: "Three notes under a two-note limit: two files, each restoring on its own with its notes' tags.",
                passphrase: "fake swift split passphrase 9",
                notes: [
                    note(1, "Split one", "<p>One</p>", tags: [work]),
                    note(2, "Split two", "<p>Two</p>"),
                    note(3, "Split three", "<p>Three</p>", tags: [work]),
                ],
                limits: AccountBackupWriter.Limits(maxNotes: 2, maxFileBytes: BackupRestore.maxFileByteCount)
            ),
        ]
    }()

    static let exportedAt = isoDate("2026-12-19T08:15:30.250Z")

    static let built: [(Case, LibraryExport)] = cases.map { testCase in
        var part = 0
        let export = try! AccountBackupWriter.write(
            testCase.notes,
            passphrase: testCase.passphrase,
            exportedAt: exportedAt,
            timeZone: ExportKit.utc,
            limits: testCase.limits,
            isCancelled: { false }
        ) { payload, passphrase in
            part += 1
            return try EncryptedBackup.create(payload: payload, passphrase: passphrase, now: exportedAt, random: .labelled("swift-account-backup:\(testCase.name):\(part)"))
        }
        return (testCase, export)
    }

    static func serialize() throws -> String {
        let json = SwiftExportFixtures.json
        var out = "{\n  \"about\": [\n"
        out += "    \(json("Written by the Swift tests. Do not edit: run YIDHAN_WRITE_SWIFT_BACKUPS=1 swift test --filter swiftBackupFilesAreCurrent")),\n"
        out += "    \(json("Every note, tag and passphrase in this file is fake."))\n  ],\n"
        out += "  \"exportedAt\": \(json(WebTimestamp.string(exportedAt))),\n"
        out += "  \"cases\": [\n"
        for (caseIndex, (testCase, export)) in built.enumerated() {
            out += "    {\n"
            out += "      \"name\": \(json(testCase.name)),\n"
            out += "      \"about\": \(json(testCase.about)),\n"
            out += "      \"passphrase\": \(json(testCase.passphrase)),\n"
            out += "      \"maxNotes\": \(testCase.limits.maxNotes),\n"
            out += "      \"noteCount\": \(export.noteCount),\n"
            out += "      \"lockedCount\": \(export.lockedCount),\n"
            out += "      \"files\": [\n"
            for (index, file) in export.files.enumerated() {
                out += "        {\n"
                out += "          \"name\": \(json(file.name)),\n"
                out += "          \"noteCount\": \(file.noteCount),\n"
                out += "          \"fileText\": \(json(String(decoding: file.data, as: UTF8.self)))\n"
                out += "        }\(index == export.files.count - 1 ? "" : ",")\n"
            }
            out += "      ],\n"
            let notes = testCase.notes.filter { !$0.decryptionFailed }
            out += "      \"expectedNotes\": [\n"
            for (index, note) in notes.enumerated() {
                out += "        {\n"
                out += "          \"title\": \(json(note.title)),\n"
                out += "          \"content\": \(json(note.content)),\n"
                out += "          \"tags\": [\(note.tags.map { json($0.name) }.joined(separator: ", "))],\n"
                out += "          \"pinned\": \(note.pinned),\n"
                out += "          \"createdAt\": \(json(WebTimestamp.string(note.createdAt!))),\n"
                out += "          \"updatedAt\": \(json(WebTimestamp.string(note.updatedAt!)))\n"
                out += "        }\(index == notes.count - 1 ? "" : ",")\n"
            }
            out += "      ]\n"
            out += "    }\(caseIndex == built.count - 1 ? "" : ",")\n"
        }
        out += "  ]\n}\n"
        return out
    }
}

@Suite("Backup: Swift-written files for the web") struct SwiftBackupFixtureTests {
    @Test func swiftBackupFilesAreCurrent() throws {
        let fresh = try SwiftBackupFixtures.serialize()
        if ProcessInfo.processInfo.environment["YIDHAN_WRITE_SWIFT_BACKUPS"] == "1" {
            try Data(fresh.utf8).write(to: SwiftBackupFixtures.url)
            print("Wrote \(SwiftBackupFixtures.url.path)")
            return
        }
        let committed = try? String(contentsOf: SwiftBackupFixtures.url, encoding: .utf8)
        #expect(committed == fresh, "swift-backup-files.json is stale. Run: YIDHAN_WRITE_SWIFT_BACKUPS=1 swift test --filter swiftBackupFilesAreCurrent")
    }

    /// Each file opens with its passphrase on the phone too, and is inside the limits.
    @Test func everyFileOpensAndIsInsideTheImportLimits() throws {
        for (testCase, export) in SwiftBackupFixtures.built {
            #expect(!export.files.isEmpty)
            for file in export.files {
                #expect(file.data.count <= BackupRestore.maxFileByteCount)
                let payload = try EncryptedBackup.open(fileData: file.data, passphrase: testCase.passphrase)
                let plan = try BackupRestorePlan.read(payload: payload, now: Date())
                #expect(plan.notes.count == file.noteCount, "\(testCase.name)/\(file.name)")
                #expect(plan.notes.count <= testCase.limits.maxNotes)
            }
        }
    }
}
