package com.yidhan.core.letters

import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.util.Locale

/** The words of "Share as letter" (`LetterCopy.swift`; most are from `ShareModal.tsx`). */
object LetterCopy {
    const val MENU_ITEM = "Share as letter"
    const val TITLE = "Share as letter"
    const val INTRO = "Anyone with the full link can read this copy. They cannot edit it. The link holds the key, so Yidhan cannot read it. The link stops working when it expires or when you stop sharing."
    const val LOADING = "Checking whether this note is shared…"
    const val EXPIRES_IN = "Link expires in"

    /** Over the choice for a letter that is out. */
    const val LIVE_EXPIRES_IN = "Expires in"
    const val INCLUDE_TITLE = "Include note title in link"
    const val KEY_WARNING = "Copy the whole link after you create it. The part after #k= is the key, and Yidhan does not keep it. Without that part, no one can open the shared note, and Yidhan cannot show the link again."
    const val CREATE = "Create share link"
    const val CREATING = "Creating link..."
    const val LINK_LABEL = "Share link"
    const val PRIVACY = "The link shows the note as it was when you made it. Later edits do not appear. The key is the part after #k=. It never reaches Yidhan's server."
    const val SHARE = "Share"
    const val STOP = "Stop sharing"
    const val STOPPING = "Stopping..."
    const val MAKE_NEW = "Make a new link"
    const val DONE = "Done"
    const val TRY_AGAIN = "Try again"
    const val ALREADY_SHARED = "This note is already shared. The full link was shown once, when you made it. Yidhan does not keep the key, so it cannot show the link again."
    const val ALREADY_SHARED_HOW = "To get a link you can copy, make a new one. The old link will stop working."

    private fun date(time: Instant, zone: ZoneId, locale: Locale) =
        DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM).withLocale(locale).format(time.atZone(zone))

    fun expires(ends: Instant, zone: ZoneId = ZoneId.systemDefault(), locale: Locale = Locale.getDefault()) = "Expires: ${date(ends, zone, locale)}"

    /** The letter a note had, or null when it had none. A live one has a screen of its own. */
    fun past(state: LetterState, zone: ZoneId = ZoneId.systemDefault(), locale: Locale = Locale.getDefault()): String? = when (state) {
        LetterState.None, is LetterState.Live -> null
        LetterState.Stopped -> "Sharing was stopped. The old link no longer works."
        is LetterState.Expired -> state.ended?.let { "The last letter expired on ${date(it, zone, locale)}. Its link no longer works." }
            ?: "The last letter has expired. Its link no longer works."
    }

    fun refusal(refusal: LetterRefusal) = when (refusal) {
        LetterRefusal.CLOSED -> "Unlock Yidhan to share this note."
        LetterRefusal.OTHER_USER -> "This note belongs to another account."
        LetterRefusal.MISSING -> "This note is no longer here."
        LetterRefusal.EMPTY -> "This note is empty. Write something, then share it."
        LetterRefusal.IN_TRASH -> "This note is in the trash. Restore it to share it."
        LetterRefusal.CONFLICT -> "This note has two versions. Choose one before you share it."
        LetterRefusal.LOCKED -> "This note cannot be opened on this device, so it cannot be shared."
        LetterRefusal.NOT_SYNCED -> "This note has changes that have not synced yet. Sharing waits until they do."
        LetterRefusal.UNSAVED_WORDS -> "This note has words that are not saved yet. Save them, then share."
        LetterRefusal.NOT_ON_SCREEN -> "This note changed on another device. Close it and open it again to see that version, then share."
        LetterRefusal.CLIENT_OUTDATED -> "Update Yidhan before sharing a new letter. You can still stop sharing existing links."
    }

    fun problem(problem: LetterProblem) = when (problem) {
        LetterProblem.OFFLINE -> "Could not reach Yidhan. Check your connection and try again."
        LetterProblem.SESSION_ENDED -> "Your session ended. Sign in again to share."
        LetterProblem.NOT_LOADED -> "Could not load share status."
        LetterProblem.NOT_CREATED -> "Failed to create share link."
        LetterProblem.NOT_STOPPED -> "Could not stop sharing. Try again."
        LetterProblem.EXPIRY_NOT_CHANGED -> "Failed to update expiration."
        LetterProblem.CLOCK_AHEAD -> "Yidhan could not set 30 days. Your phone's clock may be ahead. Check the date and time, or choose 7 days."
        LetterProblem.CHANGED_ELSEWHERE -> "This letter changed on another device. Check it before you go on."
    }

    fun notice(notice: LetterNotice) = when (notice) {
        LetterNotice.CREATED -> "Copy the whole link now. Yidhan cannot show it again."
        LetterNotice.REPLACED -> "The old link no longer works. Here is the new one."
        LetterNotice.STOPPED -> "Sharing stopped. The link no longer works."
    }
}
