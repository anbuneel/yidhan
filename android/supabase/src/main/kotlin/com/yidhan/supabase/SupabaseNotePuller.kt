package com.yidhan.supabase

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.NotePuller
import com.yidhan.core.library.PulledRows
import com.yidhan.core.library.ServerNoteRow
import com.yidhan.core.library.ServerTagRow

/**
 * [NotePuller] over PostgREST: the web's three reads (`hydrateFromServer`), each whole, or the
 * pull fails. Every request is a `GET`.
 */
internal class SupabaseNotePuller(private val tables: TableReader) : NotePuller {
    override suspend fun pull(userId: LowercaseUuid) = PulledRows(
        notes = tables.readAll(userId, "notes?select=*&order=id.asc").map(ServerNoteRow::read),
        tags = tables.readAll(userId, "tags?select=*&order=id.asc").map(ServerTagRow::read),
        noteTags = tables.tagLinks(userId),
    )
}
