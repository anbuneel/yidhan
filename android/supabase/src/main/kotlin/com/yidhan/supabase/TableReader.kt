package com.yidhan.supabase

import com.yidhan.core.crypto.LowercaseUuid
import kotlinx.serialization.json.JsonObject

/**
 * Reads every row a query gives, through PostgREST, with `GET` requests only.
 *
 * Pages follow a key, not an offset as on the web: a row deleted on another device between two
 * pages would shift a later row out of an offset read.
 */
internal class TableReader(private val api: AuthApi, private val sessions: AuthSessions) {
    /** All of it, or it throws. [after] is the filter for the rows after the last one read, and must follow the query's order. */
    suspend fun readAll(
        userId: LowercaseUuid,
        query: String,
        after: (last: JsonObject) -> String = { "id=gt.${it.uuid("id")}" },
    ): List<JsonObject> {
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

    private companion object {
        /** The web's `PAGE_SIZE` (`src/lib/supabase.ts`), and the most rows PostgREST sends at once. */
        const val PAGE_SIZE = 1000
    }
}

/** Only a UUID goes into a filter, so a stored value cannot change what the filter says. */
internal fun JsonObject.uuid(column: String): LowercaseUuid = get(column).text?.let(LowercaseUuid::parse) ?: throw serverError()
