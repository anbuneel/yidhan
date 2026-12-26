package com.yidhan.supabase

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.export.AccountExportDetails
import com.yidhan.core.export.AccountExportReader
import com.yidhan.core.export.AccountLetter
import com.yidhan.core.library.LibraryTag
import com.yidhan.core.library.LibraryTime
import com.yidhan.core.library.ServerTagRow
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject

/**
 * What the web's "Full backup" reads (`LettingGoModal.tsx`): the account, its tags, and its
 * letters as `fetchAllNoteShares` in `src/services/notes.ts` asks for them. `GET` requests only.
 * The web writes no letters when it cannot read them; here the backup fails instead, because a
 * file that looks whole and is not is worse than none.
 */
internal class SupabaseAccountExportReader(
    private val api: AuthApi,
    private val sessions: AuthSessions,
    private val tables: TableReader,
) : AccountExportReader {
    override suspend fun read(userId: LowercaseUuid): AccountExportDetails {
        val user = sessions.send(userId) { api.user(it) }
        val account = user.account()
        if (account.userId != userId) throw serverError()
        // Row-level security gives only the reader's own rows. The filter and the check are for the day it does not.
        fun List<JsonObject>.own() = onEach { if (it.uuid("user_id") != userId) throw serverError() }
        val tags = tables.readAll(userId, "tags?select=id,name,color,user_id&user_id=eq.$userId&order=id.asc").own()
        val letters = tables.readAll(
            userId,
            "note_shares?select=id,share_token,expires_at,created_at,note_id,user_id,notes!inner(id)&user_id=eq.$userId&revoked_at=is.null&order=id.asc",
        ).own()
        return AccountExportDetails(
            displayName = account.metadata["full_name"].text?.ifEmpty { null },
            email = user["email"].text.orEmpty(),
            tags = tags.map(ServerTagRow::read).map { LibraryTag(it.id, it.name, it.color) },
            letters = letters.map(::letter).sortedByDescending { LibraryTime.parse(it.createdAt) ?: throw serverError() },
        )
    }

    private fun letter(row: JsonObject) = AccountLetter(
        noteId = row.uuid("note_id").value,
        token = row["share_token"].text ?: throw serverError(),
        expiresAt = row["expires_at"].let { if (it is JsonNull) null else it.text ?: throw serverError() },
        createdAt = row["created_at"].text ?: throw serverError(),
    )
}
