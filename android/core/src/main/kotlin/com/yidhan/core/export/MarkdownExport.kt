package com.yidhan.core.export

import com.yidhan.core.export.LibraryExporter.Limits
import com.yidhan.core.library.LibraryNote
import java.time.Instant
import java.time.ZoneId

/**
 * The web's "Export (Markdown)" (`downloadMarkdownZip` in `src/utils/exportImport.ts`,
 * `MarkdownExport.swift`), byte for byte. The web's importer reads it back.
 *
 * One text file, each note under a heading with its title and tags. Pins and dates are not in it.
 * A locked note is left out and counted. The importer has a size limit for it and no limit on
 * notes, so a library over 10 MiB is split.
 */
object MarkdownExporter {
    /** Calls [checkCancelled] before each note; it stops the export by throwing. */
    fun export(
        notes: List<LibraryNote>,
        exportedAt: Instant,
        zone: ZoneId = ZoneId.systemDefault(),
        maxBytes: Int = Limits.WEB.maxBytes,
        checkCancelled: () -> Unit = {},
    ): LibraryExport {
        val exportable = notes.filter { it.opened != null }
        val lockedCount = notes.size - exportable.size
        if (exportable.isEmpty()) return LibraryExport(emptyList(), 0, lockedCount)
        val split = FileSplit(head = "", separator = "\n\n---\n\n", tail = "", Limits(Int.MAX_VALUE, maxBytes))
        for (note in exportable) {
            checkCancelled()
            split.add(noteText(note))
        }
        return LibraryExport(split.files("yidhan-export", "md", "text/markdown", exportedAt, zone), exportable.size, lockedCount)
    }

    /** `exportNoteToMarkdown`. */
    private fun noteText(note: LibraryNote): String {
        val text = checkNotNull(note.opened).text
        val tags = if (note.tags.isEmpty()) "" else note.tags.joinToString(", ", "\nTags: ") { it.name }
        return "---\n# ${text.title.ifEmpty { "Untitled" }}$tags\n---\n\n${WebMarkdown.htmlToMarkdown(text.content)}"
    }
}
