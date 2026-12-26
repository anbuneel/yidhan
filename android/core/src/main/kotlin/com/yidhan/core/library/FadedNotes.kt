package com.yidhan.core.library

import java.time.Duration
import java.time.Instant
import java.time.ZoneId
import java.time.temporal.ChronoUnit

/** A note in the trash ("Faded notes"), decrypted in memory. A locked one can be restored and deleted too: neither touches its ciphertext. */
data class FadedNote(val note: LibraryNote, val deletedAt: Instant)

/**
 * The trash's 30 days (`FADED_NOTES_RETENTION_DAYS` in `services/notes.ts`, `FadedNotes.swift`). A note
 * past them is hidden here. The web and the server's job delete it, never this app.
 */
object FadedNoteRetention {
    const val DAYS = 30L
    private val kept = Duration.ofDays(DAYS)

    /** A note deleted before this is not shown. */
    fun cutoff(now: Instant): Instant = now - kept

    /** `getDaysRemaining` in `FadedNoteCard.tsx`: days on the reader's calendar until the note is deleted. */
    fun daysRemaining(deletedAt: Instant, now: Instant, zone: ZoneId = ZoneId.systemDefault()): Long {
        fun day(time: Instant) = time.atZone(zone).toLocalDate()
        return ChronoUnit.DAYS.between(day(now), day(deletedAt + kept)).coerceAtLeast(0)
    }
}

/** The words of pin, delete and the trash (`NoteActionCopy` in `FadedNotes.swift`), from the web. */
object NoteActionCopy {
    const val MENU = "Note actions"
    const val PIN = "Pin note"
    const val UNPIN = "Unpin note"
    const val DELETE = "Delete note"

    const val MOVED = "Note moved to Faded notes"
    const val UNDO = "Undo"
    const val RESTORED = "Note restored"
    const val UNDO_FAILED = "Couldn't restore the note. It's still in Faded notes."

    /** A change that this device could not store. */
    const val NOT_SAVED = "That change was not saved. Try again."

    const val FADED = "Faded notes"
    const val FADED_INTRO = "Deleted notes stay here for 30 days. Restore one to move it back to your library."
    const val FADED_EMPTY_TITLE = "No faded notes"
    const val FADED_EMPTY_BODY = "Notes you delete stay here for 30 days."
    const val FADED_FAILED = "Failed to load faded notes"
    const val RESTORE = "Restore note"
    const val DELETE_FOREVER = "Delete permanently"
    const val DELETE_FOREVER_TITLE = "Delete permanently?"
    const val DELETE_FOREVER_BODY = "This can't be undone."
    const val CANCEL = "Cancel"
    const val DELETE_ALL = "Delete all"
    const val DELETE_ALL_TITLE = "Delete all faded notes?"
    const val DELETED = "Note permanently deleted"
    const val ALL_DELETED = "All faded notes deleted"
    const val RESTORE_FAILED = "Failed to restore note"
    const val DELETE_FAILED = "Failed to delete note"
    const val DELETE_ALL_FAILED = "Failed to empty faded notes"

    /** Only where the conflict cannot open instead. */
    const val DELETE_IN_CONFLICT = "This note changed on two devices. Choose a version before you delete it."

    fun deleteAllBody(count: Int) = "$count note${if (count == 1) "" else "s"} will be deleted. This can't be undone."

    /** `getDeletionCountdown`. */
    fun countdown(daysRemaining: Long) = when (daysRemaining) {
        0L -> "Deleted today"
        1L -> "Deleted tomorrow"
        else -> "Deleted in $daysRemaining days"
    }
}
