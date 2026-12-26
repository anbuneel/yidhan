package com.yidhan.core.backup

import java.text.NumberFormat
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.util.Locale

/** The words of the encrypted backup and its restore (`BackupCopy` and `RestoreCopy` in Swift). */
object BackupCopy {
    const val SECTION = "Encrypted backup"
    const val HINT = "Every note, encrypted with a passphrase you choose. It restores here or on the web."
    const val HINT_WITH_RESTORE = "$HINT A restore adds notes and never replaces any."

    // Making one

    const val CREATE_TITLE = "Choose a passphrase"
    const val CREATE_BODY = "Separate from your account passphrase. We cannot recover it: if you lose it, the backup cannot be opened."
    const val PASSPHRASE = "Backup passphrase"
    const val CONFIRM = "Confirm backup passphrase"
    const val CREATE = "Encrypt backup"
    const val CANCEL = "Cancel"
    const val DONE = "Done"

    // Restoring one

    const val RESTORE = "Restore a backup"
    const val READING = "Reading the file…"
    const val OPEN_TITLE = "Open this backup"
    const val OPEN_BODY = "Enter the passphrase you chose when this backup was made. It is not your account passphrase."
    const val OPEN = "Open backup"
    const val OPENING = "Opening…"
    const val CONFIRM_RESTORE = "Restore"
    const val RESTORING = "Restoring…"
    const val TOO_LARGE = "File too large. Maximum size is 10MB."
    const val UNREADABLE = "That file could not be read."
    const val EMPTY = "This backup holds no notes. Nothing was restored."
    const val NOT_SAVED = "The backup could not be restored. Nothing was changed."
    const val NOT_LOADED = "Your notes are not open yet. Nothing was restored. Try again once they show."
    const val LOCKED = "The app locked before the backup was restored. Nothing was restored."
    const val ADDS = "Restored notes are added beside the notes you have. Nothing here is replaced. A note that is already here, with the same words, is left out."
    const val SYNCS = "They sync when this phone is online."

    fun refused(refusal: BackupRefusedException) = "Nothing was restored. Import failed: ${refusal.message}"

    fun contents(notes: Int, tags: Int) = if (tags == 0) "${count(notes, "note")}." else "${count(notes, "note")} and ${count(tags, "tag")}."

    fun newTags(count: Int) = "${count(count, "tag")} ${if (count == 1) "is" else "are"} new to this account."

    fun made(at: Instant, zone: ZoneId = ZoneId.systemDefault(), locale: Locale = Locale.getDefault()): String =
        "Made ${DateTimeFormatter.ofLocalizedDateTime(FormatStyle.MEDIUM, FormatStyle.SHORT).withLocale(locale).format(at.atZone(zone))}."

    /** What a restore came to, a sentence for each line. */
    fun done(added: Int, alreadyHere: Int): List<String> = when {
        added == 0 -> listOf("Every note in this backup is already here. No note was added.")
        else -> listOfNotNull(
            "Restored ${count(added, "note")}.",
            "${count(alreadyHere, "note")} ${if (alreadyHere == 1) "was" else "were"} already here.".takeIf { alreadyHere > 0 },
            SYNCS,
        )
    }

    private fun count(count: Int, unit: String) = "${NumberFormat.getIntegerInstance().format(count)} $unit${if (count == 1) "" else "s"}"
}
