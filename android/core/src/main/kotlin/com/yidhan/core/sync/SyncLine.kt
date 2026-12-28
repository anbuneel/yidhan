package com.yidhan.core.sync

/**
 * Why a change is blocked, in plain words (`describeSyncFailure` in `syncErrorMessages.ts`,
 * `BlockedReason` in `SyncStatusLine.swift`).
 *
 * The recorded error picks a sentence and is never part of one: it can hold the server's words, or
 * the id of a note or a tag.
 */
object BlockedReason {
    const val UNKNOWN = "This change could not be saved yet."
    const val WAITING_FOR_RELATED = "Waiting for a related note to finish syncing."
    const val SERVER_REFUSED = "The server refused this change. It needs attention from the app owner."
    const val MISSING_ENCRYPTION = "This note is missing its encryption details, so it cannot be saved."
    const val PREDATES_ENCRYPTION = "This note predates the encryption upgrade and needs to be re-saved."

    /** The web adds "It will be retried.", which is not so here. */
    const val NOT_CONFIRMED = "The server accepted this change but did not confirm it."

    /** The iPhone's: a new tag waits for a blocked rename or delete of the tag that has its name. Retry sends both, in order. */
    const val WAITING_FOR_TAG = "Waiting for another blocked change to a tag on this device."

    /** Null when no error was recorded. */
    fun of(error: String?): String? = when {
        error.isNullOrBlank() -> null
        "waits for the blocked change" in error -> WAITING_FOR_TAG
        "[23503]" in error || "foreign key" in error -> WAITING_FOR_RELATED
        listOf("[42501]", "[23502]", "row-level security", "violates not-null").any { it in error } -> SERVER_REFUSED
        "chk_notes_e2ee_only" in error || "chk_note_shares_e2ee_only" in error -> MISSING_ENCRYPTION
        error.contains("plaintext", ignoreCase = true) -> PREDATES_ENCRYPTION
        "did not appear on the server" in error -> NOT_CONFIRMED
        else -> UNKNOWN
    }
}

/**
 * The line over the library when changes do not get through (`SyncIndicator.tsx`,
 * `SyncStatusLine.swift`). Nothing when all is well, and it never says "synced".
 */
sealed interface SyncLine {
    data object Hidden : SyncLine

    data class Blocked(val count: Long, val reason: String?, val retry: Retry) : SyncLine

    data object Offline : SyncLine

    /** Waiting for [StuckClock.AFTER_MILLIS] by now. */
    data class Pending(val count: Long) : SyncLine

    enum class Retry {
        AVAILABLE,

        /** One runs. The button is there and does nothing. */
        RUNNING,

        /** No button until the phone is online. */
        OFFLINE,

        /** No button: the server's database is behind this build. */
        DATABASE_BEHIND,

        /** No button: this build is below `min_android_version`. */
        CLIENT_OUTDATED,
    }

    val text: String?
        get() = when (this) {
            Hidden -> null
            is Blocked -> if (reason == null) "${changes(count)} blocked and awaiting retry" else "${changes(count)} blocked: $reason"
            Offline -> "Offline"
            is Pending -> "$count pending"
        }

    /** What a screen reader says. */
    val spoken: String?
        get() = when (this) {
            Offline -> "Offline - changes saved locally"
            is Pending -> "${changes(count)} pending sync"
            else -> text
        }

    companion object {
        const val RETRY = "Retry blocked changes"
        const val RETRYING = "Retrying..."
        const val RECONNECT = "Reconnect to retry"

        /** The iPhone's. The web offers the retry, which then sends nothing. */
        const val WAITS_FOR_DATABASE = "Retry waits for the database update."
        const val WAITS_FOR_UPDATE = "Update Yidhan to retry."

        private fun changes(count: Long) = if (count == 1L) "1 change" else "$count changes"

        /** Blocked comes first, then offline, then what is stuck, as on the web. */
        fun of(
            pending: Long,
            blocked: Long,
            blockedError: String?,
            isOnline: Boolean,
            isStuck: Boolean,
            isRetrying: Boolean,
            isDatabaseBehind: Boolean,
            isClientOutdated: Boolean = false,
        ): SyncLine = when {
            blocked > 0 -> Blocked(
                blocked, BlockedReason.of(blockedError),
                when {
                    isDatabaseBehind -> Retry.DATABASE_BEHIND
                    isClientOutdated -> Retry.CLIENT_OUTDATED
                    isRetrying -> Retry.RUNNING
                    !isOnline -> Retry.OFFLINE
                    else -> Retry.AVAILABLE
                },
            )
            !isOnline -> Offline
            isStuck && pending > 0 -> Pending(pending)
            else -> Hidden
        }
    }
}

/** Whether something has waited without a break for 30 seconds (`useSyncStatus.ts`). Times are in milliseconds, of any clock. */
class StuckClock {
    private var since: Long? = null

    fun isStuck(pending: Long, now: Long): Boolean {
        since = if (pending == 0L) null else since ?: now
        return since.let { it != null && now - it >= AFTER_MILLIS }
    }

    /** When to look again. Null when nothing waits. */
    val stuckAt get() = since?.plus(AFTER_MILLIS)

    companion object {
        /** `STUCK_THRESHOLD_MS`. */
        const val AFTER_MILLIS = 30_000L
    }
}
