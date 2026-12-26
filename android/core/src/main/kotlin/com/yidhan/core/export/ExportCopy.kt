package com.yidhan.core.export

import java.text.NumberFormat

/** The exports' words (`ExportCopy` and `AccountExportCopy` in Swift), from the web's `Header.tsx`, `LettingGoModal.tsx` and `exportImport.ts`. */
object ExportCopy {
    const val NOT_ENCRYPTED = "Exported files are not encrypted."
    const val FULL_BACKUP_HINT = "The full backup also holds your email and your letters’ links, and needs a connection."
    const val SAVE = "Save file"
    const val SAVED = "Saved."
    const val DONE = "Done"
    const val CANCEL = "Cancel"
    const val SAVE_FAILED = "Could not save the export"
    const val NOTHING_TO_EXPORT = "There are no notes to export."
    private const val ENCRYPTED = "Encrypted with your backup passphrase. Keep it somewhere safe: without it the backup cannot be opened."
    private const val NO_NOTES = "No notes, in 1 file. It holds your email and tags."

    fun action(format: ExportFormat) = when (format) {
        ExportFormat.JSON -> "Export (JSON)"
        ExportFormat.MARKDOWN -> "Export (Markdown)"
        ExportFormat.FULL_BACKUP -> "Full backup (JSON)"
        ExportFormat.ENCRYPTED_BACKUP -> "Encrypted backup (.yidhan)"
    }

    fun preparing(format: ExportFormat) = when (format) {
        ExportFormat.JSON, ExportFormat.MARKDOWN -> "Preparing your export"
        ExportFormat.FULL_BACKUP -> "Preparing your full backup"
        ExportFormat.ENCRYPTED_BACKUP -> "Encrypting…"
    }

    fun failure(failed: ExportState.Failed) = when (failed.format) {
        ExportFormat.JSON -> SAVE_FAILED
        ExportFormat.MARKDOWN -> "Could not save the Markdown export"
        ExportFormat.FULL_BACKUP -> if (failed.isOffline) {
            "The full backup needs a connection: it reads your email and your letters from the server. Connect, then try again. Export (JSON) works without one."
        } else {
            "The full backup could not be made. Try again in a moment."
        }
        ExportFormat.ENCRYPTED_BACKUP -> "Failed to create the encrypted backup. Please try again."
    }

    /** Why there is more than one file. The web's importer has no limit on the notes in a Markdown file. */
    fun split(format: ExportFormat) = when (format) {
        ExportFormat.JSON -> "The web imports up to 1,000 notes or 10 MB per file, so the export is split. Import each file."
        ExportFormat.MARKDOWN -> "The web imports up to 10 MB per file, so the export is split. Import each file."
        ExportFormat.FULL_BACKUP -> "The web imports up to 1,000 notes or 10 MB per file, so the backup is split. Each file carries your email, tags and letters."
        ExportFormat.ENCRYPTED_BACKUP -> "The web restores up to 1,000 notes or 10 MB per file, so the backup is split. Restore each file, with the same passphrase."
    }

    fun savePart(part: Int, parts: Int) = "Save file $part of $parts"
    fun savedPart(part: Int, parts: Int) = "File $part of $parts saved."

    /** Every sentence shown over a finished export, in order. */
    fun lines(export: LibraryExport, format: ExportFormat): List<String> = listOfNotNull(
        when {
            export.files.isEmpty() -> NOTHING_TO_EXPORT
            export.noteCount == 0 -> NO_NOTES
            else -> "${count(export.noteCount, "note")}, in ${count(export.files.size, "file")}."
        },
        "It lists ${count(export.letterCount, "letter")}.".takeIf { export.letterCount > 0 },
        split(format).takeIf { export.files.size > 1 },
        omitted(export.lockedCount).takeIf { export.lockedCount > 0 },
        oversized(export.oversizedCount).takeIf { export.oversizedCount > 0 },
        (if (format == ExportFormat.ENCRYPTED_BACKUP) ENCRYPTED else NOT_ENCRYPTED).takeIf { export.files.isNotEmpty() },
    )

    /** `describeOmittedNotes`, word for word. */
    private fun omitted(count: Int) = "${count(count, "note")} could not be included — " +
        "${if (count == 1) "it" else "they"} could not be opened on this device."

    private fun oversized(count: Int) = if (count == 1) {
        "1 note is larger than 10 MB. The web cannot import the file that holds it."
    } else {
        "${number(count)} notes are larger than 10 MB. The web cannot import the files that hold them."
    }

    private fun count(count: Int, unit: String) = "${number(count)} $unit${if (count == 1) "" else "s"}"
    private fun number(count: Int): String = NumberFormat.getIntegerInstance().format(count)
}
