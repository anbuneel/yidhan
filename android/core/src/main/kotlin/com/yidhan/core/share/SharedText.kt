package com.yidhan.core.share

import com.yidhan.core.crypto.NoteValidation
import com.yidhan.core.library.NotePreview
import com.yidhan.core.notehtml.NoteDocument

/**
 * "Copy as text" (`NoteCopyText.swift`, for a note of any kind): the title or "Untitled", an empty
 * line, then a line for each block. A nested list is two spaces further in, each line of a quote
 * starts with "> ", a rule is "---", and code is as it is stored.
 */
object SharedText {
    fun of(title: String, document: NoteDocument): String =
        title.ifEmpty { NotePreview.UNTITLED } + "\n\n" + NoteValidation.ecmaScriptTrim(PrintedBlock.of(document).joinToString("\n", transform = ::lines))

    private fun lines(block: PrintedBlock): String {
        val marker = when (val marker = block.marker) {
            null -> ""
            PrintedBlock.Marker.Bullet -> "• "
            is PrintedBlock.Marker.Number -> "${marker.number}. "
            is PrintedBlock.Marker.Checkbox -> if (marker.isChecked) "[x] " else "[ ] "
        }
        val words = if (block.kind == PrintedBlock.Kind.Rule) "---" else block.text
        return ("  ".repeat((block.listDepth - 1).coerceAtLeast(0)) + marker + words).split('\n').joinToString("\n") { "> ".repeat(block.quoteDepth) + it }
    }
}
