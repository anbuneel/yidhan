package com.yidhan.supabase

import com.yidhan.core.library.LibraryRows
import com.yidhan.core.library.noteId
import com.yidhan.core.library.toJson
import com.yidhan.core.store.TestAccountSetting
import com.yidhan.core.sync.PullServer
import com.yidhan.core.sync.SessionEndedException
import com.yidhan.core.sync.SyncFailure
import com.yidhan.core.sync.SyncFailureException
import com.yidhan.core.vault.VaultProcedureException
import com.yidhan.core.vault.webAccount
import com.yidhan.supabase.RecordingServer.Companion.REFRESH
import java.time.Instant
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

private val account get() = webAccount("migrated")
private val other get() = webAccount("migrated-other-user")

/** A time a microsecond after the one before. */
private fun time(micros: Int) = "2026-12-20T09:00:00.%06d+00:00".format(micros)

/** The reads of a pull as they go out, page by page (`SyncPullRecordingTests.swift`). */
class PullServerTest {
    private val rows = LibraryRows(account)
    private val storage = MemoryStorage()
    private val sealed = rows.note(1, "Fake").toJson()

    private fun note(number: Int, micros: Int) =
        JsonObject(sealed + mapOf("id" to JsonPrimitive(noteId(number).value), "updated_at" to JsonPrimitive(time(micros))))

    private fun tag(number: Int, micros: Int) = JsonObject(
        mapOf(
            "id" to JsonPrimitive(noteId(number).value), "name" to JsonPrimitive("Tag $number"), "color" to JsonNull,
            "created_at" to JsonPrimitive(time(0)), "updated_at" to JsonPrimitive(time(micros)),
        ),
    )

    private fun link(note: Int, tag: Int) =
        JsonObject(mapOf("note_id" to JsonPrimitive(noteId(note).value), "tag_id" to JsonPrimitive(noteId(tag).value)))

    private fun server(vararg tables: Pair<String, List<JsonObject>>) =
        RecordingServer(account, other).apply { account(account.name).tables += tables }

    private suspend fun RecordingServer.puller(): PullServer {
        val gateway = gateway(storage).also { it.signIn(account.name, PASSWORD) }
        return assertNotNull(gateway.pullServer(account.userId, TestAccountSetting(account.userId)))
    }

    private val every = listOf<Pair<String, suspend PullServer.() -> Collection<Any>>>(
        "notes" to { notes(null) },
        "notes" to { noteIds() },
        "tags" to { tags(null) },
        "tags" to { tagIds() },
        "note_tags" to { tagLinks() },
        "note_tags" to { tagLinks(noteId(1)) },
    )

    // Where it should not fire

    @Test
    fun `an account that may not edit gets no puller, and nothing is asked for another`() = runBlocking {
        val server = server("notes" to listOf(note(1, 1)))
        val gateway = server.gateway(storage)
        assertNull(gateway.pullServer(account.userId, TestAccountSetting(null)))
        assertNull(gateway.pullServer(account.userId, TestAccountSetting(other.userId)))
        val puller = gateway.pullServer(account.userId, TestAccountSetting(account.userId))!!
        for ((_, read) in every) assertFailsWith<SessionEndedException> { puller.read() }
        gateway.signIn(other.name, PASSWORD)
        for ((_, read) in every) assertFailsWith<VaultProcedureException> { puller.read() }
        assertEquals(1, server.lines.size)
    }

    @Test
    fun `a later page that fails fails the whole read, and signs nobody out`() {
        val tables = arrayOf(
            "notes" to (1..1001).map { note(it, it) },
            "tags" to (1..1001).map { tag(it, it) },
            "note_tags" to (1..1001).map { link(1, it) },
        )
        for ((table, read) in every) for ((trouble, failure) in listOf(
            Scripted.NoConnection to SyncFailure.noAnswer(),
            Scripted.Reply(500, "XX000", "fake reason") to SyncFailure("fake reason", 500, "XX000"),
            // A missing grant, not a bad token.
            Scripted.Reply(403, "42501", "fake reason") to SyncFailure("fake reason", 403, "42501"),
            Scripted.PretendOnly to SyncFailure("Unreadable answer from the server", askedToRetry = true),
        )) runBlocking {
            val server = server(*tables)
            val puller = server.puller()
            server.before = { request ->
                if (request.table == table && ("&or=" in request.line || "&id=gt" in request.line || "&tag_id=gt" in request.line)) {
                    server.before = {}
                    server.script(table, trouble)
                }
            }
            assertEquals(failure, assertFailsWith<SyncFailureException> { puller.read() }.failure, table)
            assertNotNull(storage.text)
            assertEquals(3, server.lines.size)
        }
    }

    @Test
    fun `a row that does not read fails the read`() = runBlocking {
        for (bad in listOf("title" to JsonPrimitive(3), "id" to JsonPrimitive("not-a-uuid"))) {
            val puller = server("notes" to listOf(note(1, 1), JsonObject(note(2, 2) + bad))).puller()
            assertTrue(assertFailsWith<SyncFailureException> { puller.notes(null) }.failure.askedToRetry)
        }
        // The key of the next page. Only a time and a UUID go into a filter.
        val rows = (1..1000).map { note(it, 5) }
        val broken = server("notes" to rows.dropLast(1) + JsonObject(rows.last() + ("updated_at" to JsonPrimitive("x\",id.gt.0"))))
        assertFailsWith<SyncFailureException> { broken.puller().notes(null) }
        Unit
    }

    // The reads

    @Test
    fun `each read is a GET with its key`() = runBlocking {
        val server = server("notes" to listOf(note(1, 1)), "tags" to listOf(tag(5, 1)), "note_tags" to listOf(link(1, 5)))
        val puller = server.puller()
        val since = Instant.parse("2026-12-20T08:59:59.123Z")
        assertEquals(1, puller.notes(null).size)
        assertEquals(time(1), puller.notes(since).single().updatedAt)
        assertEquals(setOf(noteId(1)), puller.noteIds())
        assertEquals("Tag 5", puller.tags(since).single().name)
        assertEquals(setOf(noteId(5)), puller.tagIds())
        assertEquals(1, puller.tagLinks().size)
        assertEquals(
            listOf(
                "GET /rest/v1/notes?select=*&order=updated_at.asc,id.asc&limit=1000",
                "GET /rest/v1/notes?select=*&updated_at=gt.2026-12-20T08%3A59%3A59.123Z&order=updated_at.asc,id.asc&limit=1000",
                "GET /rest/v1/notes?select=id&order=id.asc&limit=1000",
                "GET /rest/v1/tags?select=*&updated_at=gt.2026-12-20T08%3A59%3A59.123Z&order=updated_at.asc,id.asc&limit=1000",
                "GET /rest/v1/tags?select=id&order=id.asc&limit=1000",
                "GET /rest/v1/note_tags?select=note_id,tag_id&order=note_id.asc,tag_id.asc&limit=1000",
            ),
            server.lines.drop(1),
        )
        assertEquals(emptyList(), server.violations)
    }

    @Test
    fun `one note, and the links of one note, are read alone`() = runBlocking {
        val server = server(
            "notes" to listOf(note(1, 1), note(2, 2)),
            "note_tags" to (1..1200).map { link(1, it) }.shuffled() + link(2, 1),
        )
        val puller = server.puller()
        assertEquals(noteId(2), puller.note(noteId(2))?.id)
        assertNull(puller.note(noteId(3)))
        assertEquals(1200, puller.tagLinks(noteId(1)).toSet().size)
        assertEquals(listOf(noteId(1).value), puller.tagLinks(noteId(2)).map { it.tagId })
        assertEquals("GET /rest/v1/notes?select=*&id=eq.${noteId(2)}", server.lines[1])
        assertEquals("GET /rest/v1/note_tags?select=note_id,tag_id&note_id=eq.${noteId(1)}&order=tag_id.asc&limit=1000&tag_id=gt.${noteId(1000)}", server.lines[4])
        assertEquals(emptyList(), server.violations)
    }

    @Test
    fun `a library past 1000 rows is read whole, also where many rows share a time`() = runBlocking {
        val server = server(
            "notes" to (1..2500).map { note(it, it / 700) }.shuffled(),
            "tags" to (1..1200).map { tag(it, 1200 - it) },
            // The page ends inside a note.
            "note_tags" to (1..3).flatMap { note -> (1..700).map { link(note, it) } }.shuffled(),
        )
        val puller = server.puller()
        val notes = puller.notes(null)
        assertEquals((1..2500).map(::noteId), notes.map { it.id })
        assertEquals((1..2500).map(::noteId).toSet(), puller.noteIds())
        assertEquals((1200 downTo 1).map { "Tag $it" }, puller.tags(null).map { it.name })
        assertEquals(1200, puller.tagIds().size)
        assertEquals(2100, puller.tagLinks().toSet().size)
        assertEquals(
            "GET /rest/v1/notes?select=*&order=updated_at.asc,id.asc&limit=1000&or=" +
                "%28updated_at.gt.%222026-12-20T09%3A00%3A00.000001%2B00%3A00%22%2Cand%28updated_at.eq.%222026-12-20T09%3A00%3A00.000001%2B00%3A00%22%2Cid.gt.${noteId(1000)}%29%29",
            server.lines[2],
        )
    }

    /** By id alone the first note would be missed, and the later one would move the cursor past it. */
    @Test
    fun `a note changed after its page was read comes again`() = runBlocking {
        val notes = (1..1500).map { note(it, it) }
        val server = server("notes" to notes)
        val puller = server.puller()
        server.before = { request ->
            if ("&or=" in request.line) server.account(account.name).tables["notes"] = notes.drop(1).dropLast(1) + note(1, 8000) + note(1500, 9000)
        }
        val read = puller.notes(null)
        assertEquals(listOf(noteId(1) to time(8000), noteId(1500) to time(9000)), read.takeLast(2).map { it.id to it.updatedAt })
        assertEquals(time(1), read.first().updatedAt)
    }

    @Test
    fun `a note deleted between two pages hides no other id`() = runBlocking {
        val notes = (1..1500).map { note(it, it) }
        val server = server("notes" to notes)
        val puller = server.puller()
        server.before = { request -> if ("&id=gt" in request.line) server.account(account.name).tables["notes"] = notes.drop(1) }
        assertEquals((1..1500).map(::noteId).toSet(), puller.noteIds())
    }

    @Test
    fun `a server without the time column on tags sends them all`() = runBlocking {
        val server = server("tags" to listOf(tag(5, 1), tag(6, 2)))
        val puller = server.puller()
        server.script("tags", Scripted.Reply(400, "42703", "column tags.updated_at does not exist"))
        assertEquals(listOf("Tag 5", "Tag 6"), puller.tags(Instant.parse("2027-01-01T00:00:00Z")).map { it.name })
        assertEquals("GET /rest/v1/tags?select=*&order=id.asc&limit=1000", server.lines.last())
    }

    @Test
    fun `a refused token is refreshed once, and a refusal after that ends the session`() = runBlocking {
        val server = server("notes" to listOf(note(1, 1)))
        val puller = server.puller()
        server.revoke(account.name, accessOnly = true)
        assertEquals(1, puller.notes(null).size)
        assertEquals(1, server.lines.count { it == REFRESH })
        server.script("tags", Scripted.Reply(401), Scripted.Reply(401))
        assertFailsWith<SessionEndedException> { puller.tagIds() }
        assertNull(storage.text)
    }
}
