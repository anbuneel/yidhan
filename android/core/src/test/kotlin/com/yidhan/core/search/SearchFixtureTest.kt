package com.yidhan.core.search

import com.yidhan.core.crypto.Fixtures
import com.yidhan.core.crypto.NoteText
import com.yidhan.core.crypto.flag
import com.yidhan.core.crypto.list
import com.yidhan.core.crypto.text
import com.yidhan.core.crypto.uuid
import com.yidhan.core.library.LibraryNote
import com.yidhan.core.library.LibraryTag
import java.io.File
import java.time.Instant
import java.time.ZoneId
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive

/** `search-ranking.json`: the order and the marked words the web's MiniSearch gives. The web and the iPhone check it too. */
class SearchFixtureTest {
    private val file = Fixtures.read(File("../../tests/contract-fixtures/search-ranking.json"))

    private val notes = file.list("notes").map { note ->
        LibraryNote(
            uuid(note.text("id")),
            if (note.flag("decryptionFailed")) null else LibraryNote.Opened(NoteText(note.text("title"), note.text("content"))),
            note.flag("pinned"),
            Instant.parse(note.text("updatedAt")),
            note.getValue("tags").jsonArray.map { LibraryTag(it.jsonPrimitive.content, it.jsonPrimitive.content) },
        )
    }

    @Test
    fun `every query gives the web's notes, order and marked words`() {
        val queries = file.list("queries")
        assertTrue(queries.size >= 25)
        assertTrue(notes.any { it.opened == null })
        // One query with a composed letter, and one with the same letter in two parts.
        assertTrue(queries.any { '\u00E9' in it.text("query") } && queries.any { '\u0301' in it.text("query") })
        for (entry in queries) {
            val query = entry.text("query")
            val expected = entry.list("expected").map { note -> note.text("id") to note.getValue("terms").jsonArray.map { it.jsonPrimitive.content } }
            val outcome = ask(notes, query, ZoneId.systemDefault())
            val matches = (outcome as? SearchOutcome.Ranked)?.matches.orEmpty()
            val shown = (outcome.notes ?: notes).map { it.id.value to matches[it.id]?.terms.orEmpty().sorted() }
            assertEquals(expected, shown, "\"$query\"")
        }
    }
}
