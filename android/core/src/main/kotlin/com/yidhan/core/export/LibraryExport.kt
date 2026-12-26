package com.yidhan.core.export

import com.yidhan.core.export.WebJson.appendJson
import com.yidhan.core.library.LibraryNote
import com.yidhan.core.library.LibraryTag
import java.io.OutputStream
import java.text.Collator
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

/** One file of an export, held in memory. Nothing here writes it anywhere. */
class ExportFile internal constructor(
    val name: String,
    val noteCount: Int,
    /** Over the web importer's size limit. Only one note too large for any file makes such a file. */
    val isOverSizeLimit: Boolean,
    private val chunks: List<ByteArray>,
) {
    val size: Int = chunks.sumOf { it.size }

    fun writeTo(out: OutputStream) = chunks.forEach(out::write)
}

/** An export's files, and what was left out. */
class LibraryExport(
    val files: List<ExportFile>,
    /** Notes written, across every file. */
    val noteCount: Int,
    /** Notes left out because this device could not open them. */
    val lockedCount: Int,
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

    private val separator = ",\n".toByteArray()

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
        val head = "{\n  \"version\": 1,\n  \"exportedAt\": \"$stamp\",\n  \"notes\": [\n".toByteArray()
        val tail = "\n  ],\n  \"tags\": ${tagsJson(tagsOf(exportable))}\n}".toByteArray()

        val parts = mutableListOf<List<ByteArray>>()
        var part = mutableListOf<ByteArray>()
        var size = head.size + tail.size
        for (note in exportable) {
            checkCancelled()
            val json = noteJson(note, stamp).toByteArray()
            if (part.isNotEmpty() && (part.size == limits.maxNotes || size + separator.size + json.size > limits.maxBytes)) {
                parts += part
                part = mutableListOf()
                size = head.size + tail.size
            }
            size += json.size + if (part.isEmpty()) 0 else separator.size
            part += json
        }
        parts += part

        // Date and time are both local. The web's date is UTC, which names a file made just after midnight for the day before.
        val name = "yidhan-backup-" + DateTimeFormatter.ofPattern("yyyy-MM-dd-HHmmss", Locale.ROOT).format(exportedAt.atZone(zone))
        val files = parts.mapIndexed { index, chunks ->
            val body = chunks.flatMapIndexed { at, json -> if (at == 0) listOf(json) else listOf(separator, json) }
            val whole = listOf(head) + body + listOf(tail)
            ExportFile(
                name = if (parts.size == 1) "$name.json" else "$name-part-${index + 1}-of-${parts.size}.json",
                noteCount = chunks.size,
                isOverSizeLimit = whole.sumOf { it.size.toLong() } > limits.maxBytes,
                chunks = whole,
            )
        }
        return LibraryExport(files, exportable.size, lockedCount)
    }

    /** The notes' tags, once each, by name as the web sorts its tags. */
    private fun tagsOf(notes: List<LibraryNote>): List<LibraryTag> {
        val names = Collator.getInstance()
        return notes.flatMap { it.tags }.distinctBy { it.id }
            .sortedWith(Comparator<LibraryTag> { a, b -> names.compare(a.name, b.name) }.thenBy { it.id })
    }

    /** One note, indented as `JSON.stringify(data, null, 2)` has it. */
    private fun noteJson(note: LibraryNote, exportedAt: String): String {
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

    private fun tagsJson(tags: List<LibraryTag>): String = if (tags.isEmpty()) "[]" else {
        tags.joinToString(",\n", "[\n", "\n  ]") {
            buildString {
                append("    {\n      \"name\": ").appendJson(it.name)
                append(",\n      \"color\": ").appendJson(it.color ?: DEFAULT_TAG_COLOR).append("\n    }")
            }
        }
    }
}
