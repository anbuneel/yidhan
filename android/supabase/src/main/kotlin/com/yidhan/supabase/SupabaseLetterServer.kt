package com.yidhan.supabase

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.letters.LetterExpiry
import com.yidhan.core.letters.LetterRow
import com.yidhan.core.letters.LetterServer
import com.yidhan.core.letters.LetterServerException
import com.yidhan.core.letters.LetterServerException.Failure
import com.yidhan.core.letters.LetterWrite
import com.yidhan.core.sync.SessionEndedException
import com.yidhan.core.sync.SyncFailureException
import com.yidhan.core.vault.VaultProcedureException
import io.ktor.http.HttpMethod
import java.time.Instant
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/**
 * [LetterServer] over PostgREST: the `note_shares` requests of `src/services/notes.ts`, with the
 * iPhone's extra filters (`SupabaseLetterServer.swift`).
 *
 * - The read has stopped letters in it too, so that the sheet can say so.
 * - Every change names the token of the letter it is for. One that another device has put in its place
 *   is then not written over, stopped or given another end.
 * - A new end names a letter that has not expired. The table's policy would let an old one come back.
 *
 * An insert names no user: the column's default is the signed-in one.
 */
internal class SupabaseLetterServer(private val api: AuthApi, private val requests: SyncRequests) : LetterServer {
    override suspend fun letter(noteId: LowercaseUuid): LetterRow? {
        val rows = rows { api.table(it, "note_shares?select=*&note_id=eq.$noteId") }
        if (rows.size > 1) throw LetterServerException(Failure.UNCLEAR)
        return rows.firstOrNull()
    }

    override suspend fun insert(noteId: LowercaseUuid, write: LetterWrite) {
        val row = write.columns() + ("note_id" to JsonPrimitive(noteId.value))
        rows { api.write(it, HttpMethod.Post, "note_shares?select=*", JsonObject(row)) }
    }

    override suspend fun replace(old: LetterRow, write: LetterWrite) {
        change("id=eq.${old.id}&${old.token()}", JsonObject(write.columns() + ("revoked_at" to JsonNull)))
    }

    override suspend fun stop(letter: LetterRow, now: Instant) {
        val body = JsonObject(mapOf("revoked_at" to JsonPrimitive(now.toString())))
        asking { requests.send { api.write(it, HttpMethod.Patch, "note_shares?${letter.live()}", body) } }
    }

    override suspend fun changeExpiry(letter: LetterRow, expiry: LetterExpiry, now: Instant): LetterRow =
        change("${letter.live()}&expires_at=gt.${encoded(now.toString())}", JsonObject(mapOf("expires_at" to JsonPrimitive(expiry.from(now).toString()))))

    private fun LetterRow.token() = "share_token=eq.${encoded(token)}"
    private fun LetterRow.live() = "note_id=eq.$noteId&revoked_at=is.null&${token()}"

    private fun LetterWrite.columns() = mapOf(
        "share_token" to JsonPrimitive(token.value),
        "encrypted_payload" to JsonPrimitive(encrypted.ciphertext),
        "iv" to JsonPrimitive(encrypted.iv),
        "encryption_version" to JsonPrimitive(encrypted.version),
        "expires_at" to JsonPrimitive(expiresAt.toString()),
    )

    /** Writes to the one row that [filter] names, and returns it. */
    private suspend fun change(filter: String, body: JsonObject): LetterRow =
        rows { api.write(it, HttpMethod.Patch, "note_shares?$filter&select=*", body) }.firstOrNull() ?: throw LetterServerException(Failure.ROW_CHANGED)

    private suspend fun rows(request: suspend (accessToken: String) -> AuthReply): List<LetterRow> =
        asking { requests.reading { requests.send(request).rows().map(LetterRow::read) } }

    /** The error keeps no cause: the server's words can hold the row, with its token. */
    private suspend fun <R> asking(body: suspend () -> R): R = try {
        body()
    } catch (_: SessionEndedException) {
        throw LetterServerException(Failure.SESSION_ENDED)
    } catch (_: VaultProcedureException) {
        // Someone else has signed in.
        throw LetterServerException(Failure.SESSION_ENDED)
    } catch (error: SyncFailureException) {
        val failure = error.failure
        throw LetterServerException(
            when {
                failure.noAnswer -> Failure.NO_ANSWER
                failure.askedToRetry || (failure.status ?: 0) >= 500 -> Failure.UNCLEAR
                failure.code == "23505" -> Failure.ALREADY_THERE
                failure.code == "23514" -> Failure.TOO_LONG
                else -> Failure.REFUSED
            },
        )
    }
}
