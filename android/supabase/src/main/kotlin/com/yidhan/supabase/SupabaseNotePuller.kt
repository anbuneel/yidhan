package com.yidhan.supabase

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.NotePuller
import com.yidhan.core.library.PulledRows
import com.yidhan.core.library.ServerNoteRow
import com.yidhan.core.library.ServerNoteTagRow
import com.yidhan.core.library.ServerTagRow

/**
 * [NotePuller] over PostgREST: the web's three reads (`hydrateFromServer`), each whole, or the
 * pull fails. Every request is a `GET`.
 */
internal class SupabaseNotePuller(private val tables: TableReader) : NotePuller {
    override suspend fun pull(userId: LowercaseUuid) = PulledRows(
        notes = tables.readAll(userId, "notes?select=*&order=id.asc").map(ServerNoteRow::read),
        tags = tables.readAll(userId, "tags?select=*&order=id.asc").map(ServerTagRow::read),
        noteTags = tables.readAll(userId, "note_tags?select=note_id,tag_id&order=note_id.asc,tag_id.asc") { last ->
            val (note, tag) = last.uuid("note_id") to last.uuid("tag_id")
            "or=(note_id.gt.$note,and(note_id.eq.$note,tag_id.gt.$tag))"
        }.map(ServerNoteTagRow::read),
    )
}
