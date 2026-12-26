package com.yidhan.core.sync

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.ServerNoteRow
import com.yidhan.core.library.ServerNoteTagRow
import com.yidhan.core.library.ServerTagRow
import java.time.Instant

/**
 * The reads a pull makes of one user's rows, and those a live change needs. Each reads every page or throws, so a partial list
 * is never taken for a whole one. It cannot write: `SyncPuller` in `store` holds the rules.
 *
 * Every function can throw [SyncFailureException], [SessionEndedException], and
 * [com.yidhan.core.vault.VaultProcedureException] when someone else has signed in.
 */
interface PullServer {
    /** Whose session it reads with. */
    val userId: LowercaseUuid

    /**
     * The notes whose `updated_at` is after [changedAfter], or all of them, the oldest change
     * first. A note changed during the read can come twice. The later one is the newer.
     */
    suspend fun notes(changedAfter: Instant?): List<ServerNoteRow>

    suspend fun noteIds(): Set<LowercaseUuid>

    /** As [notes]. */
    suspend fun tags(changedAfter: Instant?): List<ServerTagRow>

    suspend fun tagIds(): Set<LowercaseUuid>

    /** Every link. The table has no time to ask by. */
    suspend fun tagLinks(): List<ServerNoteTagRow>

    // For a change that arrives live.

    suspend fun note(id: LowercaseUuid): ServerNoteRow?

    /** Every link of one note. */
    suspend fun tagLinks(noteId: LowercaseUuid): List<ServerNoteTagRow>
}
