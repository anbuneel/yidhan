package com.yidhan.supabase

import com.yidhan.core.library.LibraryRows
import com.yidhan.core.library.noteId
import com.yidhan.core.library.toJson
import com.yidhan.core.store.TestAccountSetting
import com.yidhan.core.sync.NoteWriteServer
import com.yidhan.core.sync.SessionEndedException
import com.yidhan.core.sync.SyncFailure
import com.yidhan.core.sync.SyncFailureException
import com.yidhan.core.vault.VaultProcedureException
import com.yidhan.core.vault.webAccount
import com.yidhan.supabase.RecordingServer.Companion.REFRESH
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

private val account get() = webAccount("migrated")
private val other get() = webAccount("migrated-other-user")
private const val VERSION = "2026-11-01T00:00:00.123456+00:00"

/** The requests that write, as they go out, and what each kind of answer comes to. */
class NoteWriteServerTest {
    private val row = LibraryRows(account).note(1, "Fake").toJson()
    private val tag = JsonObject(mapOf("id" to noteId(5).value, "name" to "R&D + a=b", "color" to "gold", "created_at" to VERSION).mapValues { JsonPrimitive(it.value) })
    private val body = JsonObject(mapOf("pinned" to JsonPrimitive(true)))
    private val storage = MemoryStorage()

    private fun server(answer: (Recorded) -> Pair<Int, JsonElement> = { 200 to JsonArray(listOf(row)) }) =
        RecordingServer(account, other).apply { onTableWrite = answer }

    private suspend fun RecordingServer.writer(): NoteWriteServer {
        val gateway = gateway(storage).also { it.signIn(account.name, PASSWORD) }
        return assertNotNull(gateway.noteWriteServer(account.userId, TestAccountSetting(account.userId)))
    }

    private val every = listOf<Pair<String, suspend NoteWriteServer.() -> Any?>>(
        "GET /rest/v1/notes?select=*&id=eq.${noteId(1)}" to { note(noteId(1)) },
        "POST /rest/v1/notes?select=*" to { insertNote(body) },
        "PATCH /rest/v1/notes?id=eq.${noteId(1)}&select=*" to { updateNote(noteId(1), body) },
        "DELETE /rest/v1/notes?id=eq.${noteId(1)}" to { deleteNote(noteId(1)) },
        "GET /rest/v1/tags?select=*&id=eq.${noteId(5)}" to { tag(noteId(5)) },
        "GET /rest/v1/tags?select=*&name=eq.R%26D+%2B+a%3Db" to { tagNamed("R&D + a=b") },
        "POST /rest/v1/tags?select=*" to { insertTag(body) },
        "PATCH /rest/v1/tags?id=eq.${noteId(5)}&select=*" to { updateTag(noteId(5), body) },
        "DELETE /rest/v1/tags?id=eq.${noteId(5)}" to { deleteTag(noteId(5)) },
        "POST /rest/v1/note_tags" to { addTagLink(noteId(1), noteId(5)) },
        "DELETE /rest/v1/note_tags?note_id=eq.${noteId(1)}&tag_id=eq.${noteId(5)}" to { removeTagLink(noteId(1), noteId(5)) },
    )

    // Where nothing goes out

    @Test
    fun `an account that may not edit gets no writer`() = runBlocking {
        val gateway = server().gateway(storage)
        assertNull(gateway.noteWriteServer(account.userId, TestAccountSetting(null)))
        assertNull(gateway.noteWriteServer(account.userId, TestAccountSetting(other.userId)))
    }

    @Test
    fun `nothing is sent for anyone but the signed-in user`() = runBlocking {
        val server = server()
        val gateway = server.gateway(storage)
        val writer = gateway.noteWriteServer(account.userId, TestAccountSetting(account.userId))!!
        for ((name, request) in every) assertFailsWith<SessionEndedException>(name) { writer.request() }
        gateway.signIn(other.name, PASSWORD)
        for ((name, request) in every) assertFailsWith<VaultProcedureException>(name) { writer.request() }
        assertEquals(1, server.lines.size)
    }

    // The requests

    @Test
    fun `each request is the web's`() = runBlocking {
        val server = server { 200 to JsonArray(listOf(if ("/tags" in it.line) tag else row)) }
        server.account(account.name).tables += mapOf("notes" to listOf(row), "tags" to listOf(tag))
        val writer = server.writer()
        for ((_, request) in every) writer.request()
        val sent = server.requests.drop(1)
        assertEquals(every.map { it.first }, sent.map { it.line })
        assertEquals(emptyList(), server.violations)
        assertTrue(sent.all { it.authorization == "Bearer access-1" })
        for (write in sent.filter { it.isTableWrite }) {
            assertTrue((if ("select" in write.line) "return=representation" else "return=minimal") in write.headers, write.line)
        }
        assertEquals("""{"note_id":"${noteId(1)}","tag_id":"${noteId(5)}"}""", sent.single { it.line == "POST /rest/v1/note_tags" }.body)
        assertEquals(body.toString(), sent.first { it.line.startsWith("PATCH") }.body)
        assertTrue(sent.filter { it.line.startsWith("DELETE") }.all { it.body.isEmpty() })
    }

    @Test
    fun `the version filter keeps every digit and its plus sign`() = runBlocking {
        val server = server()
        server.writer().updateNote(noteId(1), body, ifUpdatedAt = VERSION)
        assertEquals(
            "PATCH /rest/v1/notes?id=eq.${noteId(1)}&updated_at=eq.2026-11-01T00%3A00%3A00.123456%2B00%3A00&select=*",
            server.lines.last(),
        )
    }

    // The answers

    @Test
    fun `rows are read whole, and no row is null`() = runBlocking {
        val server = server { 200 to JsonArray(emptyList()) }
        val writer = server.writer()
        assertNull(writer.updateNote(noteId(1), body))
        assertNull(writer.insertNote(body))
        assertNull(writer.updateTag(noteId(5), body))
        assertNull(writer.note(noteId(1)))
        assertNull(writer.tagNamed("Fake"))
        server.onTableWrite = { 201 to JsonArray(listOf(if ("/tags" in it.line) tag else row)) }
        val note = assertNotNull(writer.insertNote(body))
        assertEquals(row["updated_at"], JsonPrimitive(note.updatedAt))
        val saved = assertNotNull(writer.insertTag(body))
        assertEquals(listOf("gold", VERSION, null), listOf(saved.color, saved.createdAt, saved.updatedAt))
    }

    private fun failure(request: suspend NoteWriteServer.() -> Any?, prepare: RecordingServer.() -> Unit): SyncFailure = runBlocking {
        val server = server()
        val writer = server.writer()
        server.prepare()
        assertFailsWith<SyncFailureException> { writer.request() }.failure
    }

    @Test
    fun `a refusal keeps its status, code and message, and signs nobody out`() {
        for ((line, request) in every) {
            for ((status, code) in listOf(403 to "42501", 409 to "23505", 409 to "23503", 503 to "")) {
                val failed = failure(request) { script(Recorded(line, null, "", "").table ?: line, Scripted.Reply(status, code, "fake reason")) }
                assertEquals(SyncFailure("fake reason", status, code), failed, line)
                assertNotNull(storage.text)
            }
        }
    }

    @Test
    fun `no answer, and an auth server in trouble, blame no change`() {
        for ((line, request) in every) for (trouble in listOf(Scripted.NoConnection, Scripted.LoseTheAnswer)) {
            assertTrue(failure(request) { script(Recorded(line, null, "", "").table ?: line, trouble) }.noAnswer, line)
        }
        for (trouble in listOf(Scripted.NoConnection, Scripted.Reply(503), Scripted.Reply(429))) {
            val failed = failure({ insertNote(body) }) {
                nowSeconds += RecordingServer.LIFETIME
                script(REFRESH, trouble)
            }
            assertTrue(failed.noAnswer)
            assertNotNull(storage.text)
        }
    }

    @Test
    fun `an answer that does not read is asked for again`() {
        for (answer in listOf(
            JsonObject(emptyMap()),
            JsonArray(listOf(JsonNull)),
            JsonArray(listOf(row, row)),
            JsonArray(listOf(JsonObject(row + ("pinned" to JsonPrimitive("yes"))))),
        )) {
            val failed = failure({ insertNote(body) }) { onTableWrite = { 200 to answer } }
            assertTrue(failed.isRetryable && !failed.noAnswer, "$answer")
        }
    }

    @Test
    fun `a refused token is refreshed once, and a refusal after that ends the session`() = runBlocking {
        val server = server()
        val writer = server.writer()
        server.revoke(account.name, accessOnly = true)
        assertNotNull(writer.insertNote(body))
        assertEquals(1, server.lines.count { it == REFRESH })
        val line = "DELETE /rest/v1/notes?id=eq.${noteId(1)}"
        server.script(line, Scripted.Reply(401), Scripted.Reply(401))
        assertFailsWith<SessionEndedException> { writer.deleteNote(noteId(1)) }
        assertNull(storage.text)
    }
}
