package com.yidhan.core.export

import java.text.NumberFormat

/** The export's words (`ExportCopy` in `ExportController.swift`), from the web's `Header.tsx` and `exportImport.ts`. */
object ExportCopy {
    const val ACTION = "Export (JSON)"
    const val NOT_ENCRYPTED = "Exported files are not encrypted."
    const val PREPARING = "Preparing your export"
    const val SAVE = "Save file"
    const val SAVED = "Saved."
    const val DONE = "Done"
    const val CANCEL = "Cancel"
    const val FAILED = "Could not save the export"
    const val NOTHING_TO_EXPORT = "There are no notes to export."
    const val SPLIT = "The web imports up to 1,000 notes or 10 MB per file, so the export is split. Import each file."

    fun savePart(part: Int, parts: Int) = "Save file $part of $parts"
    fun savedPart(part: Int, parts: Int) = "File $part of $parts saved."

    /** Every sentence shown over a finished export, in order. */
    fun lines(export: LibraryExport): List<String> = listOfNotNull(
        if (export.files.isEmpty()) NOTHING_TO_EXPORT else "${count(export.noteCount, "note")}, in ${count(export.files.size, "file")}.",
        SPLIT.takeIf { export.files.size > 1 },
        omitted(export.lockedCount).takeIf { export.lockedCount > 0 },
        oversized(export.oversizedCount).takeIf { export.oversizedCount > 0 },
        NOT_ENCRYPTED.takeIf { export.files.isNotEmpty() },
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
