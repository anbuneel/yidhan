package com.yidhan.core.library

import com.yidhan.core.notehtml.ReadOnlyReason

/** Why the library could not be shown. */
enum class LibraryFailure {
    OFFLINE,

    /** The server failed, or a page of the pull did. */
    SERVER,

    /** A row is not encrypted, or does not read. Nothing is shown. */
    UNSAFE_DATA,

    /** The database lacks a migration this build needs (`SchemaGuard`). Nothing is pulled or sent. */
    DATABASE_BEHIND,

    /** This device's own copy of the notes did not open or read. */
    DEVICE,
}

/** The library's words (`LibraryCopy` in `Library.swift`), from the web's `ChapteredLibrary.tsx` and `LockedNoteCard.tsx`. */
object LibraryCopy {
    const val TITLE = "Library"
    const val EMPTY_TITLE = "Your notes await"

    /** The web's, for an account that may edit here. */
    const val EMPTY_BODY_EDITING = "Write a note to get started."
    const val EMPTY_BODY = "Write a note on the web to get started."
    const val LOADING = "Opening your notes"
    const val RETRY = "Try again"

    /** A chapter's heading, read aloud: "March, 21 notes". */
    fun chapter(label: String, count: Int) = "$label, $count note${if (count == 1) "" else "s"}"
    const val CHAPTER_OPEN = "Expanded"
    const val CHAPTER_FOLDED = "Collapsed"
    const val MENU = "Refresh, settings, lock or sign out"
    const val REFRESH = "Refresh"
    const val REFRESHING = "Refreshing..."
    const val LOCK_NOW = "Lock now"
    const val BACK = "Back"
    const val NEW_NOTE = "New note"
    const val PINNED = "Pinned"

    const val LOCKED_TITLE = "This note could not be opened"
    const val LOCKED_BODY =
        "It is still here and it is still encrypted — this device just could not unlock it. Your other notes are unaffected."

    /** Why a note opens to read only, for an account that may edit. The reason is the iPhone's (`NoteScreenCopy`). */
    fun editOnWeb(reason: ReadOnlyReason): String = "Edit this note on the web. " + when (reason) {
        ReadOnlyReason.LINK -> "It has a link the Android editor cannot keep."
        ReadOnlyReason.TEXT_ALIGN -> "It has text aligned in a way this editor does not write."
        ReadOnlyReason.HEADING_LEVEL -> "It has a small heading."
        ReadOnlyReason.LIST_ITEM_CONTENT -> "It has a list item that does not start with a paragraph."
        else -> "It has formatting the Android editor cannot keep exactly."
    }

    const val EDITING_OFF = "A database update is pending, so notes cannot be changed for now."
    const val IN_TRASH = "This note was moved to Faded notes on another device. What you write here is saved there."

    /** After a lock with a full disk (`KeptDraftCopy` on the iPhone). */
    const val LOST_TITLE = "Some words could not be kept"
    const val LOST_BODY = "Words from the last session could not be saved or kept before the app locked."
    const val LOST_DISMISS = "OK"

    fun lockedSaved(relative: String) = "Last saved $relative"

    fun failureTitle(failure: LibraryFailure) = when (failure) {
        LibraryFailure.OFFLINE -> "You are offline"
        LibraryFailure.SERVER, LibraryFailure.DEVICE -> "Your notes did not load"
        LibraryFailure.UNSAFE_DATA -> "Your notes could not be shown"
        LibraryFailure.DATABASE_BEHIND -> "A database update is pending."
    }

    fun failureBody(failure: LibraryFailure) = when (failure) {
        LibraryFailure.OFFLINE -> "Connect to the internet, then try again."
        LibraryFailure.SERVER -> "Something went wrong on the server. Try again in a moment."
        // The web's words for the same failure (`useNotesSync.ts`).
        LibraryFailure.UNSAFE_DATA -> "Could not decrypt your notes. Lock and unlock your vault, then try again."
        LibraryFailure.DATABASE_BEHIND -> DATABASE_BEHIND
        LibraryFailure.DEVICE -> "The copy of your notes on this device did not open. Try again in a moment."
    }

    /** The web's words (`databaseBehindBody` in `SyncCopy.swift`). */
    private const val DATABASE_BEHIND = "This version of Yidhan is newer than the database it syncs with, so it is holding off on " +
        "writing anything until they match. Your notes are safe and unchanged."

    /** One line over the list that a failed refresh leaves in place. */
    fun refreshFailed(failure: LibraryFailure): String {
        val reason = when (failure) {
            LibraryFailure.OFFLINE -> "You are offline."
            LibraryFailure.DATABASE_BEHIND -> return "${failureTitle(failure)} $DATABASE_BEHIND"
            else -> "Your notes did not refresh."
        }
        return "$reason These are the notes from the last time they loaded."
    }

    /** A note's tags, as the web's: two names on a card and one in a row, then "+N". */
    fun tagLine(tags: List<LibraryTag>, shown: Int = 2): String {
        val names = tags.take(shown).joinToString(" · ") { it.name }
        return if (tags.size > shown) "$names +${tags.size - shown}" else names
    }
}
