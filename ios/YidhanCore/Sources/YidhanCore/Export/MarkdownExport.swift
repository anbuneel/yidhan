import Foundation

/// The Markdown export (173-2): the web's "Export (Markdown)" (`downloadMarkdownZip` in
/// `src/utils/exportImport.ts`). Despite that function's name the web writes one `.md`
/// file, not a zip, and its import screen reads that file back (`parseMultiNoteMarkdown`).
///
/// - Each note is `exportNoteToMarkdown`: `---`, `# ` and the title ("Untitled" when
///   empty), a `Tags: ` line when it has tags (names joined by ", "), `---`, a blank
///   line, then the body from `WebMarkdown.htmlToMarkdown`. Notes are joined by
///   `\n\n---\n\n`. Pinned state and dates are not written, as on the web.
/// - A locked note (`decryptionFailed`) is left out and counted. Notes in the trash never
///   reach the library, so they are not exported; the web exports its active notes only.
/// - The name is `yidhan-export-YYYY-MM-DD-HHMMSS.md`, the web's, in local time as the
///   phone's other exports are. No title is ever in a file name.
/// - The web's import screen refuses a file over 10 MiB (`MAX_IMPORT_FILE_SIZE`); it has
///   no note count limit for Markdown. A larger library is split into parts by bytes,
///   `-part-N-of-M.md`, each in the same format, so each imports on its own. A single
///   note too large for any file goes in a file of its own and is counted.
public enum MarkdownExporter {
    /// `MAX_IMPORT_FILE_SIZE`.
    public static let maxBytes = LibraryExporter.Limits.web.maxBytes

    /// The text between two notes.
    static let separator = "\n\n---\n\n"

    /// Builds the export in memory. Checks `isCancelled` between notes and throws
    /// `CancellationError` as soon as it returns true; nothing is returned then.
    public static func export(
        _ notes: [LibraryNote],
        exportedAt: Date,
        timeZone: TimeZone = .current,
        maxBytes: Int = maxBytes,
        isCancelled: () -> Bool = { Task.isCancelled }
    ) throws -> LibraryExport {
        let exportable = notes.filter { !$0.decryptionFailed }
        let lockedCount = notes.count - exportable.count
        guard !exportable.isEmpty else {
            return LibraryExport(files: [], noteCount: 0, lockedCount: lockedCount, oversizedCount: 0)
        }

        let separatorBytes = Array(separator.utf8)
        var parts: [[[UInt8]]] = []
        var current: [[UInt8]] = []
        var currentBytes = 0
        var oversized: Set<Int> = []
        for note in exportable {
            if isCancelled() { throw CancellationError() }
            let chunk = Array(try noteText(note).utf8)
            if !current.isEmpty, currentBytes + separatorBytes.count + chunk.count > maxBytes {
                parts.append(current)
                current = []
                currentBytes = 0
            }
            currentBytes += (current.isEmpty ? 0 : separatorBytes.count) + chunk.count
            current.append(chunk)
            if current.count == 1, chunk.count > maxBytes {
                oversized.insert(parts.count)
                parts.append(current)
                current = []
                currentBytes = 0
            }
        }
        if !current.isEmpty { parts.append(current) }

        let baseName = LibraryExporter.fileBaseName(exportedAt, timeZone: timeZone, prefix: "yidhan-export")
        var files: [ExportFile] = []
        for (index, part) in parts.enumerated() {
            if isCancelled() { throw CancellationError() }
            var bytes: [UInt8] = []
            bytes.reserveCapacity(part.reduce(0) { $0 + $1.count } + separatorBytes.count * (part.count - 1))
            for (position, chunk) in part.enumerated() {
                if position > 0 { bytes += separatorBytes }
                bytes += chunk
            }
            let name = parts.count == 1 ? "\(baseName).md" : "\(baseName)-part-\(index + 1)-of-\(parts.count).md"
            files.append(ExportFile(name: name, data: Data(bytes), noteCount: part.count, isOverSizeLimit: oversized.contains(index)))
        }
        return LibraryExport(files: files, noteCount: exportable.count, lockedCount: lockedCount, oversizedCount: oversized.count)
    }

    /// `exportNoteToMarkdown`.
    static func noteText(_ note: LibraryNote) throws -> String {
        let title = note.title.isEmpty ? "Untitled" : note.title
        let tags = note.tags.isEmpty ? "" : "\nTags: " + note.tags.map(\.name).joined(separator: ", ")
        return "---\n# \(title)\(tags)\n---\n\n\(try WebMarkdown.htmlToMarkdown(note.content))"
    }
}
