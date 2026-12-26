package com.yidhan.core.session

import com.yidhan.core.crypto.LowercaseUuid

/**
 * What this phone holds for an account and the server does not (`SignOutConfirmation.swift`). It is
 * counted by note, and without a key. `hasBlocked`: some of it no connection sends by itself.
 */
sealed interface UnsentWork {
    data object Nothing : UnsentWork

    /** This many notes, one or more, have a change that was not sent, are in conflict, or have words no save could store. */
    data class Notes(val count: Int, val hasBlocked: Boolean = false) : UnsentWork

    /** No note, but changes to tags. */
    data class OtherChanges(val hasBlocked: Boolean = false) : UnsentWork

    /** It could not be read, or not counted. Never taken for nothing. */
    data object Unknown : UnsentWork
}

/** The notes this phone keeps for an account, as [AppSession] sees them. It is called on the session's thread. */
interface AccountData {
    /** Whether [userId]'s notes are kept and changed here. */
    fun holds(userId: LowercaseUuid): Boolean

    /** What a sign-out would lose. The words on screen are saved first. */
    suspend fun unsentWork(userId: LowercaseUuid): UnsentWork

    /**
     * Deletes all that is here of [userId], who has just signed out, and of nobody else. With
     * [evenUnsent] false it deletes nothing while anything is unsent: the reader has not been asked.
     * What the end of the process interrupts is finished at the next launch. Never throws.
     */
    suspend fun delete(userId: LowercaseUuid, evenUnsent: Boolean)

    /** Setup has just opened a new account here, so it gets its starter notes. */
    fun accountSetUp()
}
