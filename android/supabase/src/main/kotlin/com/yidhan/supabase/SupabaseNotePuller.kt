package com.yidhan.supabase

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.NotePuller
import com.yidhan.core.library.PulledRows
import com.yidhan.core.library.ServerNoteRow
import com.yidhan.core.library.ServerNoteTagRow
import com.yidhan.core.library.ServerTagRow
import kotlinx.serialization.json.JsonObject

/**
 * [NotePuller] over PostgREST: the web's three reads (`hydrateFromServer`), each whole, or the
 * pull fails. Every request is a `GET`.
 *
 * Pages follow a key, not an offset as on the web: a row deleted on another device between two
 * pages would shift a later row out of an offset read.
 */
internal class SupabaseNotePuller(private val api: AuthApi, private val sessions: AuthSessions) : NotePuller {
    override suspend fun pull(userId: LowercaseUuid) = PulledRows(
        notes = readAll(userId, "notes?select=*&order=id.asc", ::afterId).map(ServerNoteRow::read),
        tags = readAll(userId, "tags?select=*&order=id.asc", ::afterId).map(ServerTagRow::read),
        noteTags = readAll(userId, "note_tags?select=note_id,tag_id&order=note_id.asc,tag_id.asc") { last ->
            val (note, tag) = last.uuid("note_id") to last.uuid("tag_id")
            "or=(note_id.gt.$note,and(note_id.eq.$note,tag_id.gt.$tag))"
        }.map(ServerNoteTagRow::read),
    )

    private fun afterId(last: JsonObject) = "id=gt.${last.uuid("id")}"

    private suspend fun readAll(userId: LowercaseUuid, query: String, after: (last: JsonObject) -> String): List<JsonObject> {
        val rows = mutableListOf<JsonObject>()
        var page = "$query&limit=$PAGE_SIZE"
        while (true) {
            // 401 is PostgREST's word for a bad token. Its 403 is a missing grant, which no
            // refresh mends and which must not sign the reader out.
            val next = sessions.send(userId, isRefused = { it.status == 401 }) { api.table(it, page) }.rows()
            rows += next
            if (next.size < PAGE_SIZE) return rows
            page = "$query&limit=$PAGE_SIZE&${after(next.last())}"
        }
    }

    /** Only a UUID goes into a filter, so a stored value cannot change what the filter says. */
    private fun JsonObject.uuid(column: String) = get(column).text?.let(LowercaseUuid::parse) ?: throw serverError()

    private companion object {
        /** The web's `PAGE_SIZE` (`src/lib/supabase.ts`), and the most rows PostgREST sends at once. */
        const val PAGE_SIZE = 1000
    }
}
