package com.yidhan.core.share

import com.yidhan.core.library.NotePreview

/** The words of a note's share menu (`NoteShareCopy.swift`). */
object NoteShareCopy {
    const val MENU = "Share"

    /** Over the items that hand out readable copies. */
    const val COPIES_HEADING = "These copies are not encrypted"
    const val PDF = "Share as PDF"
    const val PRINT = "Print"
    const val COPY = "Copy as text"
    const val COPIED = "Copied"
    const val COPY_FAILED = "The note could not be put on the clipboard. Try again."
    const val PDF_FAILED = "The PDF could not be made. Try again."

    /** The print queue and its notification show this, so it is not the note's title. */
    const val PRINT_JOB = "Yidhan note"

    private const val NAME_MAX = 50
    private val refused = Regex("[/\\\\:*?\"<>|\\p{Cc}\\s\\p{Z}]+")

    /** A file name from the title, in any script: only what a file name cannot hold is taken out. */
    fun fileName(title: String, extension: String): String {
        // A leading dot hides a file.
        val words = title.replace(refused, " ").trimStart('.', ' ')
        val length = words.codePointCount(0, words.length).coerceAtMost(NAME_MAX)
        val name = words.substring(0, words.offsetByCodePoints(0, length)).trim()
        return "${name.ifEmpty { NotePreview.UNTITLED }}.$extension"
    }
}
