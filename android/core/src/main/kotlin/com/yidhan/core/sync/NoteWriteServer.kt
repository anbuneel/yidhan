package com.yidhan.core.sync

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.ServerNoteRow
import com.yidhan.core.library.ServerTagRow
import kotlinx.serialization.json.JsonObject

/** The server refused a request, or did not answer it. */
class SyncFailureException(val failure: SyncFailure) : Exception(failure.lastError)

/** The server refused the session, or there is none. Nothing more can be sent. */
class SessionEndedException : Exception()

/**
 * The requests that write one user's notes, tags and tag links, and the reads those writes
 * decide by. It sends what it is given: `ServerSyncTransport` in `store` holds the rules.
 *
 * A write that returns a row returns null when it matched none, or when the server wrote it and
 * did not show it. Only a read can tell the two apart.
 *
 * Every function can throw [SyncFailureException], [SessionEndedException], and
 * [com.yidhan.core.vault.VaultProcedureException] when someone else has signed in.
 */
interface NoteWriteServer {
    /** Whose session it writes with. */
    val userId: LowercaseUuid

    suspend fun note(id: LowercaseUuid): ServerNoteRow?

    suspend fun insertNote(row: JsonObject): ServerNoteRow?

    /** With [ifUpdatedAt], writes only while the row's `updated_at` is exactly that text, as the server sent it. */
    suspend fun updateNote(id: LowercaseUuid, changes: JsonObject, ifUpdatedAt: String? = null): ServerNoteRow?

    /** Done too when there is no such note. */
    suspend fun deleteNote(id: LowercaseUuid)

    suspend fun tag(id: LowercaseUuid): ServerTagRow?

    /** The user's tag with exactly this name. The server allows one. */
    suspend fun tagNamed(name: String): ServerTagRow?

    suspend fun insertTag(row: JsonObject): ServerTagRow?

    suspend fun updateTag(id: LowercaseUuid, changes: JsonObject): ServerTagRow?

    /** Its links go with it, and so do a deleted note's. */
    suspend fun deleteTag(id: LowercaseUuid)

    suspend fun addTagLink(noteId: LowercaseUuid, tagId: LowercaseUuid)

    suspend fun removeTagLink(noteId: LowercaseUuid, tagId: LowercaseUuid)
}
