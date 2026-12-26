package com.yidhan.supabase

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.MalformedRowException
import com.yidhan.core.library.ServerNoteRow
import com.yidhan.core.library.ServerTagRow
import com.yidhan.core.session.AuthGatewayException
import com.yidhan.core.sync.NoteWriteServer
import com.yidhan.core.sync.SessionEndedException
import com.yidhan.core.sync.SyncFailure
import com.yidhan.core.sync.SyncFailureException
import io.ktor.http.HttpMethod
import java.net.URLEncoder
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/**
 * [NoteWriteServer] over PostgREST: the requests of `processNoteOperation`, `processTagOperation`
 * and `processNoteTagOperation` in `src/services/syncEngine.ts`.
 *
 * A write that returns its row asks for a list, where supabase-js asks for one object. No row is
 * then an empty list and not an error to tell from others.
 */
internal class SupabaseNoteWriteServer(
    private val api: AuthApi,
    private val sessions: AuthSessions,
    override val userId: LowercaseUuid,
) : NoteWriteServer {
    override suspend fun note(id: LowercaseUuid) = one(ServerNoteRow::read) { api.table(it, "notes?select=*&id=eq.$id") }

    override suspend fun insertNote(row: JsonObject) = one(ServerNoteRow::read) { api.write(it, HttpMethod.Post, "notes?select=*", row) }

    override suspend fun updateNote(id: LowercaseUuid, changes: JsonObject, ifUpdatedAt: String?): ServerNoteRow? {
        // Encoded, or the + of its offset would be read as a space.
        val version = ifUpdatedAt?.let { "&updated_at=eq.${encoded(it)}" }.orEmpty()
        return one(ServerNoteRow::read) { api.write(it, HttpMethod.Patch, "notes?id=eq.$id$version&select=*", changes) }
    }

    override suspend fun deleteNote(id: LowercaseUuid) = done { api.write(it, HttpMethod.Delete, "notes?id=eq.$id") }

    override suspend fun tag(id: LowercaseUuid) = one(ServerTagRow::read) { api.table(it, "tags?select=*&id=eq.$id") }

    override suspend fun tagNamed(name: String) = one(ServerTagRow::read) { api.table(it, "tags?select=*&name=eq.${encoded(name)}") }

    override suspend fun insertTag(row: JsonObject) = one(ServerTagRow::read) { api.write(it, HttpMethod.Post, "tags?select=*", row) }

    override suspend fun updateTag(id: LowercaseUuid, changes: JsonObject) =
        one(ServerTagRow::read) { api.write(it, HttpMethod.Patch, "tags?id=eq.$id&select=*", changes) }

    override suspend fun deleteTag(id: LowercaseUuid) = done { api.write(it, HttpMethod.Delete, "tags?id=eq.$id") }

    override suspend fun addTagLink(noteId: LowercaseUuid, tagId: LowercaseUuid) = done {
        api.write(it, HttpMethod.Post, "note_tags", JsonObject(mapOf("note_id" to JsonPrimitive(noteId.value), "tag_id" to JsonPrimitive(tagId.value))))
    }

    override suspend fun removeTagLink(noteId: LowercaseUuid, tagId: LowercaseUuid) =
        done { api.write(it, HttpMethod.Delete, "note_tags?note_id=eq.$noteId&tag_id=eq.$tagId") }

    private fun encoded(value: String) = URLEncoder.encode(value, "UTF-8")

    private suspend fun done(request: suspend (accessToken: String) -> AuthReply) {
        send(request)
    }

    /** The one row in the answer, or null when it holds none. */
    private suspend fun <R> one(read: (JsonObject) -> R, request: suspend (accessToken: String) -> AuthReply): R? {
        val rows = try {
            send(request).rows().map(read)
        } catch (_: AuthGatewayException) {
            throw unreadable()
        } catch (_: MalformedRowException) {
            throw unreadable()
        }
        if (rows.size > 1) throw unreadable()
        return rows.firstOrNull()
    }

    /** A write may have landed. It is safe to send again. */
    private fun unreadable() = SyncFailureException(SyncFailure("Unreadable answer from the server", askedToRetry = true))

    private suspend fun send(request: suspend (accessToken: String) -> AuthReply): AuthReply {
        val reply = try {
            // 401 is PostgREST's word for a bad token. Its 403 is about the row, and is the answer.
            sessions.send(userId, isRefused = { it.status == 401 }, request)
        } catch (error: AuthGatewayException) {
            if (error.reason == AuthGatewayException.Reason.SESSION_REJECTED) throw SessionEndedException()
            // No connection, or no new token for now. Neither says anything about the change.
            throw SyncFailureException(SyncFailure.noAnswer())
        }
        if (!reply.isSuccess) throw SyncFailureException(SyncFailure(reply.errorMessage, reply.status, reply.errorCode))
        return reply
    }
}
