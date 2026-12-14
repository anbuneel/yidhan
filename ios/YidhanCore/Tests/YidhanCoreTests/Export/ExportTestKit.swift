import Foundation
import Testing
@testable import YidhanCore

// Shared by the export tests. Every note, title, tag and id here is made up.

enum ExportKit {
    static func id(_ n: Int) -> LowercaseUUID {
        uuid(String(format: "b0000000-0000-4000-8000-%012d", n))
    }

    /// 2026-12-13T09:30:00.000Z.
    static let exportedAt = Date(timeIntervalSince1970: 1_797_154_200)
    static let utc = TimeZone(identifier: "UTC")!

    static func note(
        _ n: Int,
        title: String = "",
        content: String = "",
        pinned: Bool = false,
        tags: [LibraryTag] = [],
        created: Date? = Date(timeIntervalSince1970: 1_796_000_000.25),
        updated: Date? = Date(timeIntervalSince1970: 1_796_500_000.5)
    ) -> LibraryNote {
        LibraryNote(
            id: id(n), title: title, content: content, decryptionFailed: false, pinned: pinned,
            createdAt: created, updatedAt: updated, tags: tags, preview: nil
        )
    }

    static func locked(_ n: Int) -> LibraryNote {
        LibraryNote(
            id: id(n), title: "", content: "", decryptionFailed: true, pinned: false,
            createdAt: Date(timeIntervalSince1970: 1_796_000_000), updatedAt: Date(timeIntervalSince1970: 1_796_000_000),
            tags: [], preview: nil
        )
    }

    static func export(_ notes: [LibraryNote], limits: LibraryExporter.Limits = .web) throws -> LibraryExport {
        try LibraryExporter.export(notes, exportedAt: exportedAt, timeZone: utc, limits: limits, isCancelled: { false })
    }

    static func text(_ file: ExportFile) -> String {
        String(decoding: file.data, as: UTF8.self)
    }

    /// The file read back as JSON, the way the web's importer starts.
    static func object(_ file: ExportFile) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: file.data) as? [String: Any])
    }

    static func notes(_ file: ExportFile) throws -> [[String: Any]] {
        try #require(try object(file)["notes"] as? [[String: Any]])
    }

    /// `n` short notes.
    static func many(_ count: Int) -> [LibraryNote] {
        (1...count).map { note($0, title: "Made-up note \($0)", content: "<p>Made-up body \($0).</p>") }
    }

    /// Notes whose export is exactly `bytes` long: three short notes and one padded with
    /// plain ASCII, which JSON writes as it is.
    static func notes(exportingTo bytes: Int) throws -> [LibraryNote] {
        func build(_ pad: Int) -> [LibraryNote] {
            [
                note(1, title: "Edge one", content: "<p>One.</p>", tags: [tag("a-tag", "edge")]),
                note(2, title: "Edge two", content: "<p>Two.</p>"),
                note(3, title: "Edge three", content: "<p>Three.</p>", pinned: true),
                note(4, title: "Edge padding", content: "<p>" + filler(pad) + "</p>"),
            ]
        }
        let base = try export(build(0), limits: LibraryExporter.Limits(maxNotes: 1000, maxBytes: .max))
        let size = base.files[0].data.count
        precondition(bytes >= size)
        return build(bytes - size)
    }

    /// Made-up prose, cut to `count` bytes. ASCII only, nothing JSON escapes.
    static func filler(_ count: Int) -> String {
        let sentence = "A made-up line of filler for the size test, nothing more. "
        var out = String(repeating: sentence, count: count / sentence.utf8.count + 1)
        out.removeLast(out.utf8.count - count)
        return out
    }

    static func tag(_ id: String, _ name: String, color: String? = "sage") -> LibraryTag {
        LibraryTag(id: id, name: name, color: color)
    }
}
