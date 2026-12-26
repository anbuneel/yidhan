package com.yidhan.supabase

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.LibraryTime
import com.yidhan.core.library.ServerNoteRow
import com.yidhan.core.library.ServerNoteTagRow
import com.yidhan.core.library.ServerTagRow
import com.yidhan.core.sync.PullServer
import com.yidhan.core.sync.SyncFailureException
import java.time.Instant
import kotlinx.serialization.json.JsonObject

/** [PullServer] over PostgREST: the reads of `doPullRemoteChanges` in `src/services/syncEngine.ts`, and of a live change. Every request is a `GET`. */
internal class SupabasePullServer(private val api: AuthApi, private val requests: SyncRequests) : PullServer {
    override val userId get() = requests.userId

    private val tables = TableReader { _, query -> requests.send { api.table(it, query) } }

    override suspend fun notes(changedAfter: Instant?) = changed("notes", changedAfter, ServerNoteRow::read)

    override suspend fun noteIds() = ids("notes")

    override suspend fun tags(changedAfter: Instant?) = try {
        changed("tags", changedAfter, ServerTagRow::read)
    } catch (error: SyncFailureException) {
        // As the web: a server without the newer `updated_at` column sends every tag.
        if (error.failure.code != MISSING_COLUMN) throw error
        requests.reading { tables.readAll(userId, "tags?select=*&order=id.asc").map(ServerTagRow::read) }
    }

    override suspend fun tagIds() = ids("tags")

    override suspend fun tagLinks(): List<ServerNoteTagRow> = requests.reading { tables.tagLinks(userId) }

    override suspend fun note(id: LowercaseUuid): ServerNoteRow? =
        requests.reading { requests.send { api.table(it, "notes?select=*&id=eq.$id") }.rows().firstOrNull()?.let(ServerNoteRow::read) }

    override suspend fun tagLinks(noteId: LowercaseUuid): List<ServerNoteTagRow> = requests.reading {
        tables.readAll(userId, "note_tags?select=note_id,tag_id&note_id=eq.$noteId&order=tag_id.asc") { last -> "tag_id=gt.${last.uuid("tag_id")}" }
            .map(ServerNoteTagRow::read)
    }

    private suspend fun ids(table: String): Set<LowercaseUuid> =
        requests.reading { tables.readAll(userId, "$table?select=id&order=id.asc").mapTo(mutableSetOf()) { it.uuid("id") } }

    /**
     * Pages by time and then by id. By id alone, a row changed after its page was read would be
     * missed, and a later page's newer row would move the pull cursor past it.
     */
    private suspend fun <R> changed(table: String, after: Instant?, read: (JsonObject) -> R): List<R> = requests.reading {
        val since = after?.let { "&updated_at=gt.${encoded(it.toString())}" }.orEmpty()
        tables.readAll(userId, "$table?select=*$since&order=updated_at.asc,id.asc") { last ->
            val (time, id) = last.time("updated_at") to last.uuid("id")
            "or=" + encoded("(updated_at.gt.\"$time\",and(updated_at.eq.\"$time\",id.gt.$id))")
        }.map(read)
    }

    /** The server's own text, which keeps its microseconds. Checked, because it goes into a filter. */
    private fun JsonObject.time(column: String): String = get(column).text?.takeIf { LibraryTime.parse(it) != null } ?: throw serverError()

    private companion object {
        const val MISSING_COLUMN = "42703"
    }
}
