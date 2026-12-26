package com.yidhan.core.library

/** Why the library could not be shown. */
enum class LibraryFailure {
    OFFLINE,

    /** The server failed, or a page of the pull did. */
    SERVER,

    /** A row is not encrypted, or does not read. Nothing is shown. */
    UNSAFE_DATA,
}

/** The library's words (`LibraryCopy` in `Library.swift`), from the web's `ChapteredLibrary.tsx` and `LockedNoteCard.tsx`. */
object LibraryCopy {
    const val TITLE = "Library"
    const val EMPTY_TITLE = "Your notes await"

    /** The web says "Write a note to get started.", which this app cannot do yet. */
    const val EMPTY_BODY = "Write a note on the web to get started."
    const val LOADING = "Opening your notes"
    const val RETRY = "Try again"
    const val MENU = "Refresh, settings, lock or sign out"
    const val REFRESH = "Refresh"
    const val REFRESHING = "Refreshing..."
    const val LOCK_NOW = "Lock now"
    const val BACK = "Back"
    const val PINNED = "Pinned"

    const val LOCKED_TITLE = "This note could not be opened"
    const val LOCKED_BODY =
        "It is still here and it is still encrypted — this device just could not unlock it. Your other notes are unaffected."

    fun lockedSaved(relative: String) = "Last saved $relative"

    fun failureTitle(failure: LibraryFailure) = when (failure) {
        LibraryFailure.OFFLINE -> "You are offline"
        LibraryFailure.SERVER -> "Your notes did not load"
        LibraryFailure.UNSAFE_DATA -> "Your notes could not be shown"
    }

    fun failureBody(failure: LibraryFailure) = when (failure) {
        LibraryFailure.OFFLINE -> "Connect to the internet, then try again."
        LibraryFailure.SERVER -> "Something went wrong on the server. Try again in a moment."
        // The web's words for the same failure (`useNotesSync.ts`).
        LibraryFailure.UNSAFE_DATA -> "Could not decrypt your notes. Lock and unlock your vault, then try again."
    }

    /** One line over the list that a failed refresh leaves in place. */
    fun refreshFailed(failure: LibraryFailure): String {
        val reason = if (failure == LibraryFailure.OFFLINE) "You are offline." else "Your notes did not refresh."
        return "$reason These are the notes from the last time they loaded."
    }

    /** A note's tags, as the web's: two names on a card and one in a row, then "+N". */
    fun tagLine(tags: List<LibraryTag>, shown: Int = 2): String {
        val names = tags.take(shown).joinToString(" · ") { it.name }
        return if (tags.size > shown) "$names +${tags.size - shown}" else names
    }
}
