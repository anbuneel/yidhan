import CryptoKit
import Foundation
import Testing
@testable import YidhanCore

/// Writes `swift-export-files.json`: export files the Swift exporter wrote, for the web's
/// importer to read. `src/utils/swiftExportImport.test.ts` feeds each one to
/// `parseImportedJSON`, checks it against the importer's limits, and checks that
/// `JSON.stringify(JSON.parse(file), null, 2)` gives back the same bytes, so the file is
/// exactly what the web's own export would write.
///
/// Each file is stored as raw DEFLATE in base64, with its byte count and SHA-256: the
/// files at the 10 MiB edge are mostly filler and shrink to a few kilobytes. The small
/// cases also list the notes the importer must return, written with every non-ASCII
/// UTF-16 unit escaped, so composed and decomposed text differ visibly in the file.
///
/// The file is committed. `swiftExportFilesAreCurrent` fails when it no longer matches
/// what this code writes. To rewrite it:
///
///     YIDHAN_WRITE_SWIFT_EXPORTS=1 swift test --filter swiftExportFilesAreCurrent
///
/// Every note is made up.
enum SwiftExportFixtures {
    static let url = Fixtures.directory.appendingPathComponent("swift-export-files.json")

    struct Case {
        let name: String
        let about: String
        let notes: [LibraryNote]
        /// List the notes the importer must return.
        let listsExpected: Bool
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

        let small = Case(
            name: "small",
            about: "Three notes, two tags, one pinned, and one locked note that is left out.",
            notes: [
                note(1, "A made-up shopping list", "<ul><li><p>Bread</p></li><li><p>Tea</p></li></ul>", tags: [home]),
                note(2, "", "<p>An untitled made-up note.</p>"),
                ExportKit.locked(3),
                note(4, "Pinned made-up plan", "<h2>Plan</h2><p>Step <strong>one</strong>.</p>", pinned: true, tags: [work, home]),
            ],
            listsExpected: true
        )

        let titles: [String] = [
            "Quotes \"double\" and 'single' and a back\\slash",
            "Tab\there, line\nbreak, return\r, form\u{0C}feed, back\u{08}space",
            "Controls \u{01}\u{1F} and delete \u{7F}",
            "Separators \u{2028} and \u{2029}",
            "Slash / and </script> and &amp; as text",
            "Composed caf\u{E9}",
            "Decomposed cafe\u{301}",
            "Both caf\u{E9} cafe\u{301}",
            "Emoji \u{1F44D}\u{1F3FD} \u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} \u{1F1EE}\u{1F1F3}",
            "\u{5E9}\u{5DC}\u{5D5}\u{5DD} \u{645}\u{631}\u{62D}\u{628}\u{627} \u{BAE}\u{BBF}\u{BA4}\u{BCD}\u{BA4}\u{BBF}\u{BB1}\u{BA9}\u{BCD} \u{65E5}\u{672C}\u{8A9E}",
            "No-break\u{A0}space and zero\u{200B}width",
            "Astral \u{1D400}\u{1D401}",
        ]
        var unicodeNotes: [LibraryNote] = titles.enumerated().map { index, title in
            note(index + 1, title, "<p>\(title.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;"))</p>", tags: index == 0 ? [unicodeTag] : [])
        }
        // Every stored form in the web corpus: each node and mark the renderer knows.
        for (index, entry) in WebNoteCorpus.loaded.cases.enumerated() {
            unicodeNotes.append(note(100 + index, "Corpus \(entry.source) \(entry.name)", entry.stored))
        }
        let unicode = Case(
            name: "unicode-and-nodes",
            about: "Titles with every character JSON escapes, composed and decomposed text, and each stored form from web-note-html.json as a body.",
            notes: unicodeNotes,
            listsExpected: true
        )

        let thousand = Case(name: "notes-1000", about: "Exactly 1,000 notes: one file.", notes: ExportKit.many(1000), listsExpected: false)
        let thousandOne = Case(name: "notes-1001", about: "1,001 notes: split into 1,000 and 1.", notes: ExportKit.many(1001), listsExpected: false)
        let limit = LibraryExporter.Limits.web.maxBytes
        let edge = Case(name: "bytes-edge", about: "Exactly 10 MiB (10,485,760 bytes): one file.", notes: try! ExportKit.notes(exportingTo: limit), listsExpected: false)
        let over = Case(name: "bytes-over", about: "One byte past 10 MiB: split in two, each part within the limit.", notes: try! ExportKit.notes(exportingTo: limit + 1), listsExpected: false)
        return [small, unicode, thousand, thousandOne, edge, over]
    }()

    static let built: [(Case, LibraryExport)] = cases.map { ($0, try! ExportKit.export($0.notes)) }

    static func serialize() throws -> String {
        var out = "{\n  \"about\": [\n"
        out += "    \(json("Written by the Swift tests. Do not edit: run YIDHAN_WRITE_SWIFT_EXPORTS=1 swift test --filter swiftExportFilesAreCurrent")),\n"
        out += "    \(json("Each file is raw DEFLATE (RFC 1951) in base64. Every note is made up. No real note content."))\n"
        out += "  ],\n"
        out += "  \"exportedAt\": \(json(WebTimestamp.string(ExportKit.exportedAt))),\n"
        out += "  \"limits\": { \"maxNotes\": \(LibraryExporter.Limits.web.maxNotes), \"maxBytes\": \(LibraryExporter.Limits.web.maxBytes) },\n"
        out += "  \"cases\": [\n"
        var caseTexts: [String] = []
        for (testCase, export) in built {
            var text = "    {\n"
            text += "      \"name\": \(json(testCase.name)),\n"
            text += "      \"about\": \(json(testCase.about)),\n"
            text += "      \"noteCount\": \(export.noteCount),\n"
            text += "      \"lockedCount\": \(export.lockedCount),\n"
            text += "      \"files\": [\n"
            text += try export.files.map { file in
                let deflated = try (file.data as NSData).compressed(using: .zlib) as Data
                return "        { \"name\": \(json(file.name)), \"noteCount\": \(file.noteCount), \"byteCount\": \(file.data.count), \"sha256\": \(json(sha256(file.data))), \"deflateBase64\": \(json(deflated.base64EncodedString())) }"
            }.joined(separator: ",\n")
            text += "\n      ]"
            if testCase.listsExpected {
                let exported = testCase.notes.filter { !$0.decryptionFailed }
                text += ",\n      \"expectedNotes\": [\n"
                text += exported.map { note in
                    let tags = "[" + note.tags.map { json($0.name) }.joined(separator: ", ") + "]"
                    return "        { \"title\": \(json(note.title)), \"content\": \(json(note.content)), \"tags\": \(tags), \"pinned\": \(note.pinned), \"createdAt\": \(json(WebTimestamp.string(note.createdAt!))), \"updatedAt\": \(json(WebTimestamp.string(note.updatedAt!))) }"
                }.joined(separator: ",\n")
                text += "\n      ],\n      \"expectedTags\": [\n"
                text += LibraryExporter.tags(of: exported).map { "        { \"name\": \(json($0.name)), \"color\": \(json($0.color ?? "stone")) }" }.joined(separator: ",\n")
                text += "\n      ]"
            }
            text += "\n    }"
            caseTexts.append(text)
        }
        out += caseTexts.joined(separator: ",\n")
        out += "\n  ]\n}\n"
        return out
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// JSON with every unit outside printable ASCII escaped.
    static func json(_ value: String) -> String {
        var out = "\""
        for unit in value.utf16 {
            switch unit {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x20..<0x7F: out.unicodeScalars.append(Unicode.Scalar(UInt8(unit)))
            default:
                let digits = String(unit, radix: 16)
                out += "\\u" + String(repeating: "0", count: 4 - digits.count) + digits
            }
        }
        return out + "\""
    }
}

@Suite("Export: Swift-written files for the web") struct SwiftExportFixtureTests {
    /// The committed file must hold exactly the bytes this code writes now. DEFLATE output
    /// can differ between zlib builds, so the files are compared after inflating.
    @Test func swiftExportFilesAreCurrent() throws {
        if ProcessInfo.processInfo.environment["YIDHAN_WRITE_SWIFT_EXPORTS"] == "1" {
            try Data(try SwiftExportFixtures.serialize().utf8).write(to: SwiftExportFixtures.url)
            print("Wrote \(SwiftExportFixtures.url.path)")
            return
        }
        let stale = "swift-export-files.json is stale. Run: YIDHAN_WRITE_SWIFT_EXPORTS=1 swift test --filter swiftExportFilesAreCurrent"
        let committed = try #require(
            try? JSONSerialization.jsonObject(with: Data(contentsOf: SwiftExportFixtures.url)) as? [String: Any],
            Comment(rawValue: stale)
        )
        let cases = try #require(committed["cases"] as? [[String: Any]])
        try #require(cases.count == SwiftExportFixtures.built.count, Comment(rawValue: stale))
        for (entry, (testCase, export)) in zip(cases, SwiftExportFixtures.built) {
            #expect(entry["name"] as? String == testCase.name, Comment(rawValue: stale))
            let files = try #require(entry["files"] as? [[String: Any]])
            try #require(files.count == export.files.count, Comment(rawValue: "\(testCase.name): \(stale)"))
            for (stored, file) in zip(files, export.files) {
                let deflated = try #require(Data(base64Encoded: stored["deflateBase64"] as? String ?? ""))
                let inflated = try (deflated as NSData).decompressed(using: .zlib) as Data
                #expect(inflated == file.data, Comment(rawValue: "\(testCase.name)/\(file.name): \(stale)"))
                #expect(stored["sha256"] as? String == SwiftExportFixtures.sha256(file.data))
                #expect(stored["name"] as? String == file.name)
            }
        }
        // The expected notes are text; compare the whole file without the deflated parts.
        let fresh = try JSONSerialization.jsonObject(with: Data(try SwiftExportFixtures.serialize().utf8)) as? [String: Any]
        let strip: ([String: Any]?) -> [[String: Any]] = { root in
            (root?["cases"] as? [[String: Any]] ?? []).map { $0.filter { $0.key != "files" } }
        }
        #expect(NSArray(array: strip(committed)).isEqual(to: strip(fresh)), Comment(rawValue: stale))
    }

    @Test func theCasesSitWhereTheyShould() throws {
        let byName = Dictionary(uniqueKeysWithValues: SwiftExportFixtures.built.map { ($0.0.name, $0.1) })
        let limit = LibraryExporter.Limits.web.maxBytes
        #expect(byName["small"]?.lockedCount == 1)
        #expect(byName["notes-1000"]?.files.map(\.noteCount) == [1000])
        #expect(byName["notes-1001"]?.files.map(\.noteCount) == [1000, 1])
        #expect(byName["bytes-edge"]?.files.map(\.data.count) == [limit])
        #expect(byName["bytes-over"]?.files.count == 2)
        #expect(byName["bytes-over"]?.files.allSatisfy { $0.data.count <= limit } == true)
        #expect((byName["unicode-and-nodes"]?.noteCount ?? 0) > WebNoteCorpus.loaded.cases.count)
    }
}
