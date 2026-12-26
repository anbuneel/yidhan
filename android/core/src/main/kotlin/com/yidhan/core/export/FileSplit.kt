package com.yidhan.core.export

import com.yidhan.core.export.LibraryExporter.Limits
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

/**
 * Notes put into as many files as [limits] ask for, each with the same [head] and [tail], so
 * each imports on its own. A note too large for any file gets one of its own.
 */
internal class FileSplit(head: String, separator: String, tail: String, private val limits: Limits) {
    private val head = head.toByteArray()
    private val separator = separator.toByteArray()
    private val tail = tail.toByteArray()

    private class Part(var size: Long) {
        val notes = mutableListOf<ByteArray>()
    }

    private fun newPart() = Part(head.size.toLong() + tail.size)
    private val parts = mutableListOf(newPart())

    fun add(note: String) {
        val bytes = note.toByteArray()
        val last = parts.last()
        if (last.notes.isNotEmpty() && (last.notes.size == limits.maxNotes || last.size + separator.size + bytes.size > limits.maxBytes)) parts += newPart()
        parts.last().run {
            size += bytes.size + if (notes.isEmpty()) 0 else separator.size
            notes += bytes
        }
    }

    /** One file with no notes when none was added. */
    fun files(prefix: String, extension: String, mimeType: String, exportedAt: Instant, zone: ZoneId): List<ExportFile> {
        // Date and time are both local. The web's date is UTC, which names a file made just after midnight for the day before.
        val name = "$prefix-" + DateTimeFormatter.ofPattern("yyyy-MM-dd-HHmmss", Locale.ROOT).format(exportedAt.atZone(zone))
        return parts.mapIndexed { index, part ->
            val body = part.notes.flatMapIndexed { at, note -> if (at == 0) listOf(note) else listOf(separator, note) }
            ExportFile(
                name = if (parts.size == 1) "$name.$extension" else "$name-part-${index + 1}-of-${parts.size}.$extension",
                mimeType = mimeType,
                noteCount = part.notes.size,
                isOverSizeLimit = part.notes.isNotEmpty() && part.size > limits.maxBytes,
                chunks = listOf(head) + body + listOf(tail),
            )
        }
    }
}
