package com.yidhan.core.export

import com.yidhan.core.export.WebJson.appendJson
import com.yidhan.core.library.LibraryNote
import com.yidhan.core.library.LibraryTag
import java.io.ByteArrayOutputStream
import java.io.OutputStream
import java.text.Collator
import java.time.Instant
import java.time.ZoneId

/** One file of an export, held in memory. Nothing here writes it anywhere. */
class ExportFile internal constructor(
    val name: String,
    /** What the system's file screen is told it is. */
    val mimeType: String,
    val noteCount: Int,
    /** Over the web importer's size limit. Only one note too large for any file makes such a file. */
    val isOverSizeLimit: Boolean,
    private val chunks: List<ByteArray>,
) {
    val size: Int = chunks.sumOf { it.size }

    fun writeTo(out: OutputStream) = chunks.forEach(out::write)

    internal fun bytes(): ByteArray = ByteArrayOutputStream(size).also(::writeTo).toByteArray()

    /** The same file with other [bytes] in it. */
    internal fun with(bytes: ByteArray, mimeType: String) = ExportFile(name, mimeType, noteCount, isOverSizeLimit, listOf(bytes))
}

/** An export's files, and what was left out. */
class LibraryExport(
    val files: List<ExportFile>,
    /** Notes written, across every file. */
    val noteCount: Int,
    /** Notes left out because this device could not open them. */
    val lockedCount: Int,
    /** Letters a full backup lists. */
    val letterCount: Int = 0,
) {
    /** Notes in a file the web importer refuses for its size. */
    val oversizedCount: Int get() = files.count { it.isOverSizeLimit }
}

/**
 * Library JSON version 1 (`LibraryExport.swift`), the format `exportNotesToJSON` writes and
 * `parseImportedJSON` reads (`src/utils/exportImport.ts`), byte for byte.
 *
 * - Bodies are the stored HTML and titles the stored text.
 * - A locked note has no text to write. It is left out and counted. Notes in the trash never
 *   reach the library, so they are not exported, as on the web.
 * - Each file stays within the importer's limits, 1,000 notes and 10 MiB. A larger library is
 *   split. A note too large for any file gets one of its own and is counted.
 * - Each file lists the tags of every exported note, so it imports on its own.
 *
 * The format has no ids, no user id, no ciphertext and no key.
 */
object LibraryExporter {
    data class Limits(val maxNotes: Int, val maxBytes: Int) {
        companion object {
            /** `MAX_IMPORT_NOTES` and `MAX_IMPORT_FILE_SIZE`. */
            val WEB = Limits(maxNotes = 1_000, maxBytes = 10 * 1024 * 1024)
        }
    }

    /** The colour the web gives a tag with none (`validateExportedTag`). */
    private const val DEFAULT_TAG_COLOR = "stone"

    /** Calls [checkCancelled] before each note; it stops the export by throwing. */
    fun export(
        notes: List<LibraryNote>,
        exportedAt: Instant,
        zone: ZoneId = ZoneId.systemDefault(),
        limits: Limits = Limits.WEB,
        checkCancelled: () -> Unit = {},
    ): LibraryExport {
        val exportable = notes.filter { it.opened != null }
        val lockedCount = notes.size - exportable.size
        if (exportable.isEmpty()) return LibraryExport(emptyList(), 0, lockedCount)

        val stamp = WebJson.timestamp(exportedAt)
        val split = FileSplit(
            head = "{\n  \"version\": 1,\n  \"exportedAt\": \"$stamp\",\n  \"notes\": [\n",
            separator = ",\n",
            tail = "\n  ],\n  \"tags\": ${tagsJson(sorted(exportable.flatMap { it.tags }))}\n}",
            limits,
        )
        for (note in exportable) {
            checkCancelled()
            split.add(noteJson(note, stamp))
        }
        return LibraryExport(split.files("yidhan-backup", "json", "application/json", exportedAt, zone), exportable.size, lockedCount)
    }

    /** Each tag once, by name as the web sorts its tags. */
    internal fun sorted(tags: List<LibraryTag>): List<LibraryTag> {
        val names = Collator.getInstance()
        return tags.distinctBy { it.id }
            .sortedWith(Comparator<LibraryTag> { a, b -> names.compare(a.name, b.name) }.thenBy { it.id })
    }

    /** One note, indented as `JSON.stringify(data, null, 2)` has it. */
    internal fun noteJson(note: LibraryNote, exportedAt: String): String {
        val text = checkNotNull(note.opened).text
        // The web's notes always have both dates. One that is missing takes the other.
        val created = (note.createdAt ?: note.editedAt)?.let(WebJson::timestamp) ?: exportedAt
        val updated = note.editedAt?.let(WebJson::timestamp) ?: created
        return buildString(text.content.length + text.title.length + 256) {
            append("    {\n      \"title\": ").appendJson(text.title)
            append(",\n      \"content\": ").appendJson(text.content)
            append(",\n      \"tags\": ")
            if (note.tags.isEmpty()) append("[]") else {
                note.tags.joinTo(this, ",\n", "[\n", "\n      ]") { buildString { append("        ").appendJson(it.name) } }
            }
            append(",\n      \"pinned\": ").append(note.pinned)
            append(",\n      \"createdAt\": \"").append(created)
            append("\",\n      \"updatedAt\": \"").append(updated).append("\"\n    }")
        }
    }

    internal fun tagsJson(tags: List<LibraryTag>): String = if (tags.isEmpty()) "[]" else {
        tags.joinToString(",\n", "[\n", "\n  ]") {
            buildString {
                append("    {\n      \"name\": ").appendJson(it.name)
                append(",\n      \"color\": ").appendJson(it.color ?: DEFAULT_TAG_COLOR).append("\n    }")
            }
        }
    }
}
