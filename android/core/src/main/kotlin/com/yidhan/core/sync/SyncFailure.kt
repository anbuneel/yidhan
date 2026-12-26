package com.yidhan.core.sync

/**
 * Why one queued change was not sent.
 *
 * [status] and [code] decide whether it is tried again. [message] never does: a refusal whose
 * text says "network" would otherwise be sent for ever (`isRetryableError` in
 * `src/services/syncEngine.ts`).
 */
data class SyncFailure(
    val message: String,
    /** The HTTP status, when the server answered. */
    val status: Int? = null,
    /** The Postgres or PostgREST code, such as `23503`. */
    val code: String? = null,
    /**
     * The request got no answer: no connection, a timeout, a dropped connection, a captive
     * portal's certificate. It says nothing about the change, so it never uses up a try
     * (`DECISIONS.md`, 2026-12-25). The web sees it as status 0.
     */
    val noAnswer: Boolean = false,
    /** The sender asks for another try, and says why in [message] (`RetryableSyncError`). */
    val askedToRetry: Boolean = false,
) {
    val isRetryable: Boolean
        get() = noAnswer || askedToRetry || code in PASSING_CODES ||
            (status != null && (status in PASSING_STATUSES || status >= 500))

    /** For the entry's `lastError`. The code comes first: it is what explains a blocked change. */
    val lastError: String
        get() {
            val text = message.trim().ifEmpty { "Unknown sync failure" }
            return if (code.isNullOrEmpty()) text else "[$code] $text"
        }

    companion object {
        fun noAnswer(message: String = "No answer from the server") = SyncFailure(message, noAnswer = true)

        /** Timeout, too early, too many requests. */
        private val PASSING_STATUSES = setOf(408, 425, 429)

        /** `TRANSIENT_ERROR_CODES`, without the browser's transport codes, which are [noAnswer] here. */
        private val PASSING_CODES = setOf(
            // Postgres: serialization, deadlock, lock not available.
            "40001", "40P01", "55P03",
            // A tag link that arrived before its note or tag.
            "23503",
            // PostgREST: the token ran out on the way.
            "PGRST301",
        )
    }
}
