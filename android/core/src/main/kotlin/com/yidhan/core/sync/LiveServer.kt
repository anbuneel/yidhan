package com.yidhan.core.sync

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.ServerNoteRow
import com.yidhan.core.library.ServerTagRow
import kotlinx.coroutines.flow.Flow

/** One change on the server, made by any device, this one too. Ciphertext, like every row. */
sealed interface LiveEvent {
    /** From here on every change arrives. A pull has to bring the ones before. */
    data object Opened : LiveEvent

    /**
     * Made or changed. The server leaves out a large column that did not change, so after a pin of
     * a long note the ciphertext can be missing.
     */
    data class NoteChanged(val row: ServerNoteRow) : LiveEvent

    /** Deleted for good. The server sends every user's deletes, so the note can be a stranger's. */
    data class NoteDeleted(val id: LowercaseUuid) : LiveEvent

    data class TagChanged(val row: ServerTagRow) : LiveEvent

    data class TagDeleted(val id: LowercaseUuid) : LiveEvent

    /** A tag was put on the note, or taken off it. */
    data class LinksChanged(val noteId: LowercaseUuid) : LiveEvent
}

/** One user's changes as they happen (`subscribeToNotes`, `subscribeToTags`, `subscribeToNoteTags`). */
interface LiveServer {
    val userId: LowercaseUuid

    /**
     * Opens a stream when collected, and closes it when the collector is cancelled. It never ends
     * by itself without throwing [SyncFailureException], [SessionEndedException], or
     * [com.yidhan.core.vault.VaultProcedureException] when someone else has signed in.
     */
    fun events(): Flow<LiveEvent>
}
