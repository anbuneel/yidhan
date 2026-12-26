package com.yidhan.supabase

import com.yidhan.core.library.Library
import com.yidhan.core.library.LibraryFailure
import com.yidhan.core.library.LibraryRows
import com.yidhan.core.library.LibraryState
import com.yidhan.core.library.MalformedRowException
import com.yidhan.core.library.noteId
import com.yidhan.core.library.toJson
import com.yidhan.core.session.AuthGatewayException
import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.vault.VaultProcedureException
import com.yidhan.core.vault.webAccount
import com.yidhan.supabase.RecordingServer.Companion.REFRESH
import com.yidhan.supabase.RecordingServer.Companion.SIGN_IN
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

private val account get() = webAccount("migrated")
private val other get() = webAccount("migrated-other-user")

private fun tag(number: Int) = JsonObject(
    mapOf("id" to JsonPrimitive(noteId(number).value), "name" to JsonPrimitive("tag $number"), "color" to JsonNull),
)

private fun link(note: Int, tag: Int) =
    JsonObject(mapOf("note_id" to JsonPrimitive(noteId(note).value), "tag_id" to JsonPrimitive(noteId(tag).value)))

/** The real puller against tables in memory, with every request recorded. */
class NotePullerTest {
    private val rows = LibraryRows(account)

    private fun server(vararg tables: Pair<String, List<JsonObject>>) =
        RecordingServer(account, other).apply { account(account.name).tables += tables }

    private suspend fun RecordingServer.signedIn(storage: MemoryStorage = MemoryStorage()) =
        gateway(storage).also { it.signIn(account.name, PASSWORD) }

    private val RecordingServer.reads get() = requests.mapNotNull { it.table }
    private val twoNotes get() = "notes" to rows.two().notes.map { it.toJson() }

    // Where it should not fire

    @Test
    fun `a page that fails, fails the pull, and trouble never signs out`() {
        for (table in listOf("notes", "tags", "note_tags")) {
            for ((trouble, reason) in listOf(
                Scripted.NoConnection to AuthGatewayException.Reason.NETWORK,
                Scripted.Reply(500) to AuthGatewayException.Reason.SERVER,
                Scripted.Reply(429) to AuthGatewayException.Reason.SERVER,
                // A missing grant, not a bad token.
                Scripted.Reply(403, "42501") to AuthGatewayException.Reason.SERVER,
                // An object where the rows should be.
                Scripted.PretendOnly to AuthGatewayException.Reason.SERVER,
            )) runBlocking {
                val storage = MemoryStorage()
                val server = server(twoNotes)
                val gateway = server.signedIn(storage)
                server.script(table, trouble)
                assertEquals(reason, assertFailsWith<AuthGatewayException> { gateway.notePuller.pull(account.userId) }.reason)
                assertNotNull(storage.text)
                assertTrue(REFRESH !in server.lines)
            }
        }
    }

    @Test
    fun `a pull for anyone but the signed-in user sends nothing`() = runBlocking {
        val server = server(twoNotes)
        val gateway = server.signedIn()
        assertFailsWith<VaultProcedureException> { gateway.notePuller.pull(other.userId) }
        gateway.signOut()
        assertFailsWith<AuthGatewayException> { gateway.notePuller.pull(account.userId) }
        assertEquals(emptyList(), server.reads)
    }

    @Test
    fun `a sign-in as someone else half way ends the pull and leaves their session alone`() = runBlocking {
        val server = server(twoNotes)
        val storage = MemoryStorage()
        val gateway = server.signedIn(storage)
        server.before = { request ->
            if (request.table == "notes") {
                server.before = {}
                gateway.signOut()
                gateway.signIn(other.name, PASSWORD)
            }
        }
        assertFailsWith<VaultProcedureException> { gateway.notePuller.pull(account.userId) }
        assertTrue("access-2" in assertNotNull(storage.text))
        assertEquals(listOf("notes"), server.reads)
    }

    @Test
    fun `a row that does not read fails the pull`() = runBlocking {
        val bad = JsonObject(rows.note(3, "Bad").toJson() + ("title" to JsonPrimitive(3)))
        val gateway = server("notes" to twoNotes.second + bad).signedIn()
        assertFailsWith<MalformedRowException> { gateway.notePuller.pull(account.userId) }
        Unit
    }

    // The pull

    @Test
    fun `every page of every table is read, in key order`() = runBlocking {
        val server = server(
            "tags" to (1..2500).map(::tag),
            // 2000 links: the page ends inside note 2, and the last page is empty.
            "note_tags" to (1..4).flatMap { note -> (1..500).map { link(note, it) } }.shuffled(),
            twoNotes,
        )
        val pulled = server.signedIn().notePuller.pull(account.userId)
        assertEquals(rows.two().notes.map { it.id }, pulled.notes.map { it.id })
        assertEquals((1..2500).map { "tag $it" }, pulled.tags.map { it.name })
        assertEquals(2000, pulled.noteTags.toSet().size)
        assertEquals(listOf("notes", "tags", "tags", "tags", "note_tags", "note_tags", "note_tags"), server.reads)
        assertEquals(emptyList(), server.violations)
    }

    @Test
    fun `a row deleted between two pages hides no other row`() = runBlocking {
        val server = server("tags" to (1..1500).map(::tag))
        val gateway = server.signedIn()
        server.before = { request ->
            if ("id=gt" in request.line) server.account(account.name).tables["tags"] = (2..1500).map(::tag)
        }
        assertEquals(1500, gateway.notePuller.pull(account.userId).tags.size)
    }

    @Test
    fun `a refused token is refreshed once, and a refusal after that ends the session`() = runBlocking {
        val server = server(twoNotes)
        val storage = MemoryStorage()
        val gateway = server.signedIn(storage)
        server.revoke(account.name, accessOnly = true)
        assertEquals(2, gateway.notePuller.pull(account.userId).notes.size)
        assertEquals(1, server.lines.count { it == REFRESH })
        server.script("tags", Scripted.Reply(401), Scripted.Reply(401))
        val error = assertFailsWith<AuthGatewayException> { gateway.notePuller.pull(account.userId) }
        assertEquals(AuthGatewayException.Reason.SESSION_REJECTED, error.reason)
        assertNull(storage.text)
    }

    @Test
    fun `the library opens over the real session, sends no write, and signs out when the session is over`() = runBlocking {
        val server = server(twoNotes)
        val gateway = server.gateway()
        val session = appSession(gateway)
        val library = Library(session, gateway.notePuller, this)
        session.start().join()
        session.signIn(account.name, PASSWORD).join()
        session.unlock(account.passphrase.toCharArray()).join()
        library.load().join()
        assertEquals(2, assertIs<LibraryState.Loaded>(library.state.value).notes.size)

        server.account(account.name).tables["notes"] = listOf(rows.plaintext(1).toJson())
        library.load().join()
        assertEquals(LibraryState.Failed(LibraryFailure.UNSAFE_DATA), library.state.value)

        server.revoke(account.name)
        library.load().join()
        assertEquals(Screen.SIGN_IN, session.state.value.screen)
        assertEquals(LibraryState.Idle, library.state.value)
        assertEquals(emptyList(), server.violations)
        assertEquals(1, server.lines.count { it == SIGN_IN })
    }
}
