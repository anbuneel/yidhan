import Foundation

/// One file of an export: its name and its bytes, in memory. Nothing here writes a file.
public struct ExportFile: Equatable, Sendable {
    public let name: String
    public let data: Data
    public let noteCount: Int
    /// The file is over the web importer's size limit. Only a single note too large for
    /// any file makes one.
    public let isOverSizeLimit: Bool
}

/// The result of an export: the files to share, and what was left out.
public struct LibraryExport: Equatable, Sendable {
    public let files: [ExportFile]
    /// Notes written, across every file.
    public let noteCount: Int
    /// Notes left out because they could not be opened on this device.
    public let lockedCount: Int
    /// Notes written into a file the web importer will refuse for its size.
    public let oversizedCount: Int

    public var isEmpty: Bool { files.isEmpty }
}

/// Library JSON v1, the format `exportNotesToJSON` writes and `parseImportedJSON` reads
/// (`src/utils/exportImport.ts`).
///
/// - The bytes match the web's: `JSON.stringify(data, null, 2)`, the same keys in the
///   same order, `toISOString()` timestamps, no trailing newline (`WebJSON`).
/// - Bodies are the raw stored HTML. Titles are the stored plain text.
/// - A locked note (`decryptionFailed`) has no text to write. It is left out and counted,
///   as `partitionExportableNotes` does. A note for another user is locked too.
/// - Notes in the trash never reach the library (`LibraryBuilder`), so they are not
///   exported. The web exports its active notes only, the same rule.
/// - Each file stays within the importer's limits: 1,000 notes (`MAX_IMPORT_NOTES`) and
///   10 MiB (`MAX_IMPORT_FILE_SIZE`, checked against the file's byte size). A larger
///   library is split into parts. A single note too large for any file goes in a file of
///   its own and is counted, so the user is told.
/// - Each part carries the tags of every exported note, with their colours, so any part
///   imports on its own with its notes' tags. The web's single file lists every tag the
///   account has; tags on no exported note are left out here.
///
/// The format has no ids, no user id, no ciphertext and no key.
public enum LibraryExporter {
    public struct Limits: Equatable, Sendable {
        public var maxNotes: Int
        public var maxBytes: Int

        public init(maxNotes: Int, maxBytes: Int) {
            self.maxNotes = maxNotes
            self.maxBytes = maxBytes
        }

        /// `MAX_IMPORT_NOTES` and `MAX_IMPORT_FILE_SIZE`.
        public static let web = Limits(maxNotes: 1000, maxBytes: 10 * 1024 * 1024)
    }

    /// The colour the web gives a tag with none (`validateExportedTag`).
    static let defaultTagColor = "stone"

    /// Builds the export in memory. Checks `isCancelled` between notes and throws
    /// `CancellationError` as soon as it returns true; nothing is returned then.
    public static func export(
        _ notes: [LibraryNote],
        exportedAt: Date,
        timeZone: TimeZone = .current,
        limits: Limits = .web,
        isCancelled: () -> Bool = { Task.isCancelled }
    ) throws -> LibraryExport {
        let exportable = notes.filter { !$0.decryptionFailed }
        let lockedCount = notes.count - exportable.count
        guard !exportable.isEmpty else {
            return LibraryExport(files: [], noteCount: 0, lockedCount: lockedCount, oversizedCount: 0)
        }

        let stamp = WebTimestamp.string(exportedAt)
        let head = Array("{\n  \"version\": 1,\n  \"exportedAt\": ".utf8) + WebJSON.string(stamp) + Array(",\n  \"notes\": ".utf8)
        let tail = Array(",\n  \"tags\": ".utf8) + tagsSection(tags(of: exportable)) + Array("\n}".utf8)

        // Each note's text does not depend on where it sits, so the size of a part is
        // known before it is joined.
        var parts: [[[UInt8]]] = []
        var current: [[UInt8]] = []
        var currentBytes = 0
        var oversized: Set<Int> = []
        for note in exportable {
            if isCancelled() { throw CancellationError() }
            let chunk = noteChunk(note, exportedAt: stamp)
            if !current.isEmpty {
                let grown = fileSize(head: head, tail: tail, noteBytes: currentBytes + chunk.count, noteCount: current.count + 1)
                if current.count + 1 > limits.maxNotes || grown > limits.maxBytes {
                    parts.append(current)
                    current = []
                    currentBytes = 0
                }
            }
            current.append(chunk)
            currentBytes += chunk.count
            if current.count == 1, fileSize(head: head, tail: tail, noteBytes: chunk.count, noteCount: 1) > limits.maxBytes {
                // Too large for any file: alone in its own, and counted.
                oversized.insert(parts.count)
                parts.append(current)
                current = []
                currentBytes = 0
            }
        }
        if !current.isEmpty { parts.append(current) }

        let baseName = fileBaseName(exportedAt, timeZone: timeZone)
        var files: [ExportFile] = []
        files.reserveCapacity(parts.count)
        for (index, part) in parts.enumerated() {
            if isCancelled() { throw CancellationError() }
            let bytes = assemble(head: head, tail: tail, notes: part)
            let name = parts.count == 1 ? "\(baseName).json" : "\(baseName)-part-\(index + 1)-of-\(parts.count).json"
            files.append(ExportFile(name: name, data: Data(bytes), noteCount: part.count, isOverSizeLimit: oversized.contains(index)))
        }
        return LibraryExport(files: files, noteCount: exportable.count, lockedCount: lockedCount, oversizedCount: oversized.count)
    }

    /// `yidhan-backup-YYYY-MM-DD-HHMMSS`, the web's name. The web takes the date in UTC
    /// and the time in local time; this takes both in local time, so a file made just
    /// after midnight is not named for the day before.
    static func fileBaseName(_ date: Date, timeZone: TimeZone, prefix: String = "yidhan-backup") -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        func two(_ value: Int?) -> String { String(format: "%02d", value ?? 0) }
        return "\(prefix)-\(String(format: "%04d", c.year ?? 0))-\(two(c.month))-\(two(c.day))-\(two(c.hour))\(two(c.minute))\(two(c.second))"
    }

    /// The tags of the exported notes, once each, sorted by name as the web sorts its
    /// tag list (`localeCompare`).
    static func tags(of notes: [LibraryNote]) -> [LibraryTag] {
        var seen: Set<String> = []
        var tags: [LibraryTag] = []
        for note in notes {
            for tag in note.tags where seen.insert(tag.id).inserted {
                tags.append(tag)
            }
        }
        return sorted(tags)
    }

    /// By name, as the web sorts its tag list (`localeCompare`), then by id.
    static func sorted(_ tags: [LibraryTag]) -> [LibraryTag] {
        tags.sorted {
            let order = $0.name.localizedCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    /// One note, indented as the fourth level of `JSON.stringify(data, null, 2)`.
    static func noteChunk(_ note: LibraryNote, exportedAt: String) -> [UInt8] {
        // The web's notes always carry both dates. A row missing one takes the other,
        // then the export time, so the field is never empty.
        let created = note.createdAt.map(WebTimestamp.string) ?? note.updatedAt.map(WebTimestamp.string) ?? exportedAt
        let updated = note.updatedAt.map(WebTimestamp.string) ?? created

        var out: [UInt8] = []
        out.reserveCapacity(note.content.utf8.count + note.title.utf8.count + 256)
        out += Array("    {\n      \"title\": ".utf8)
        WebJSON.appendString(note.title, to: &out)
        out += Array(",\n      \"content\": ".utf8)
        WebJSON.appendString(note.content, to: &out)
        out += Array(",\n      \"tags\": ".utf8)
        if note.tags.isEmpty {
            out += Array("[]".utf8)
        } else {
            out += Array("[\n".utf8)
            for (index, tag) in note.tags.enumerated() {
                if index > 0 { out += Array(",\n".utf8) }
                out += Array("        ".utf8)
                WebJSON.appendString(tag.name, to: &out)
            }
            out += Array("\n      ]".utf8)
        }
        out += Array(",\n      \"pinned\": \(note.pinned ? "true" : "false"),\n      \"createdAt\": ".utf8)
        WebJSON.appendString(created, to: &out)
        out += Array(",\n      \"updatedAt\": ".utf8)
        WebJSON.appendString(updated, to: &out)
        out += Array("\n    }".utf8)
        return out
    }

    static func tagsSection(_ tags: [LibraryTag]) -> [UInt8] {
        guard !tags.isEmpty else { return Array("[]".utf8) }
        var out = Array("[\n".utf8)
        for (index, tag) in tags.enumerated() {
            if index > 0 { out += Array(",\n".utf8) }
            out += Array("    {\n      \"name\": ".utf8)
            WebJSON.appendString(tag.name, to: &out)
            out += Array(",\n      \"color\": ".utf8)
            WebJSON.appendString(tag.color ?? defaultTagColor, to: &out)
            out += Array("\n    }".utf8)
        }
        out += Array("\n  ]".utf8)
        return out
    }

    /// The byte size of a file holding notes whose texts add up to `noteBytes`.
    static func fileSize(head: [UInt8], tail: [UInt8], noteBytes: Int, noteCount: Int) -> Int {
        let notes = noteCount == 0 ? 2 : 2 + noteBytes + 2 * (noteCount - 1) + 4 // "[\n" … ",\n" … "\n  ]"
        return head.count + notes + tail.count
    }

    static func assemble(head: [UInt8], tail: [UInt8], notes: [[UInt8]]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(fileSize(head: head, tail: tail, noteBytes: notes.reduce(0) { $0 + $1.count }, noteCount: notes.count))
        out += head
        if notes.isEmpty {
            out += Array("[]".utf8)
        } else {
            out += Array("[\n".utf8)
            for (index, note) in notes.enumerated() {
                if index > 0 { out += Array(",\n".utf8) }
                out += note
            }
            out += Array("\n  ]".utf8)
        }
        out += tail
        return out
    }
}
