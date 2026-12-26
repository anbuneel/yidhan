package com.yidhan.supabase

import com.yidhan.core.export.ExportController
import com.yidhan.core.export.ExportFormat
import com.yidhan.core.export.ExportState
import com.yidhan.core.library.Library
import com.yidhan.core.library.LibraryRows
import com.yidhan.core.library.noteId
import com.yidhan.core.library.toJson
import com.yidhan.core.session.AuthGatewayException
import com.yidhan.core.store.TestAccountSetting
import com.yidhan.core.vault.VaultProcedureException
import com.yidhan.core.vault.webAccount
import com.yidhan.supabase.RecordingServer.Companion.EMAIL
import com.yidhan.supabase.RecordingServer.Companion.GET_USER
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

/** The real reader against tables in memory, with every request recorded. */
class AccountExportReaderTest {
    private fun tag(number: Int, user: String = account.userId.value) = JsonObject(
        mapOf("id" to noteId(number).value, "name" to "tag $number", "color" to null, "user_id" to user).mapValues { JsonPrimitive(it.value) },
    )

    private fun letter(number: Int, createdAt: String, expiresAt: String? = null, revokedAt: String? = null, user: String = account.userId.value) = JsonObject(
        mapOf(
            "id" to noteId(number).value, "note_id" to noteId(100 + number).value, "share_token" to "token-$number", "user_id" to user,
            "created_at" to createdAt, "expires_at" to expiresAt, "revoked_at" to revokedAt,
        ).mapValues { JsonPrimitive(it.value) },
    )

    private fun server(vararg tables: Pair<String, List<JsonObject>>) =
        RecordingServer(account, other).apply { account(account.name).tables += tables }

    private suspend fun RecordingServer.signedIn(storage: MemoryStorage = MemoryStorage()) =
        gateway(storage).also { it.signIn(account.name, PASSWORD) }

    // Where it should not fire

    @Test
    fun `any part that fails, fails the whole, and trouble never signs out`() {
        for (part in listOf(GET_USER, "tags", "note_shares")) {
            for ((trouble, reason) in listOf(
                Scripted.NoConnection to AuthGatewayException.Reason.NETWORK,
                Scripted.Reply(500) to AuthGatewayException.Reason.SERVER,
                Scripted.PretendOnly to AuthGatewayException.Reason.SERVER,
            )) runBlocking {
                val storage = MemoryStorage()
                val server = server()
                val gateway = server.signedIn(storage)
                server.script(part, trouble)
                assertEquals(reason, assertFailsWith<AuthGatewayException>(part) { gateway.accountExportReader.read(account.userId) }.reason)
                assertNotNull(storage.text)
            }
        }
    }

    @Test
    fun `a row of another user fails the read`() = runBlocking {
        val theirs = other.userId.value
        for (table in listOf("tags" to listOf(tag(1), tag(2, theirs)), "note_shares" to listOf(letter(1, "2026-12-01T00:00:00+00:00", user = theirs)))) {
            val gateway = server(table).signedIn()
            assertFailsWith<AuthGatewayException> { gateway.accountExportReader.read(account.userId) }
        }
    }

    @Test
    fun `a read for anyone but the signed-in user sends nothing`() = runBlocking {
        val server = server()
        val gateway = server.signedIn()
        val before = server.lines
        assertFailsWith<VaultProcedureException> { gateway.accountExportReader.read(other.userId) }
        assertEquals(before, server.lines)
    }

    /** The account may edit here, so the app holds a writer and the server would take a write. */
    @Test
    fun `no export writes, and every read is the user's own, even where notes can be written`() = runBlocking {
        val server = server(
            "notes" to LibraryRows(account).two().notes.map { it.toJson() },
            "tags" to listOf(tag(1)),
            "note_shares" to listOf(letter(1, "2026-12-01T09:00:00+00:00")),
        ).apply { onTableWrite = { error("a write: ${it.line}") } }
        val gateway = server.gateway()
        assertNotNull(gateway.noteWriteServer(account.userId, TestAccountSetting(account.userId)))
        val session = appSession(gateway)
        val library = Library(session, gateway.notePuller, this)
        val exports = ExportController(library, this, gateway.accountExportReader, { error("no backup here") })
        session.start().join()
        session.signIn(account.name, PASSWORD).join()
        session.unlock(account.passphrase.toCharArray()).join()
        library.load().join()
        settled()
        val before = server.requests.size
        for (format in ExportFormat.PLAIN) {
            exports.prepare(format)?.join()
            assertEquals(2, assertIs<ExportState.Ready>(exports.state.value, "$format").export.noteCount)
        }
        val sent = server.requests.drop(before)
        // Only the full backup asks for anything.
        assertEquals(listOf(null, "tags", "note_shares"), sent.map { it.table })
        for (request in sent) {
            assertTrue(request.line.startsWith("GET ") && request.body.isEmpty(), request.line)
            assertEquals("Bearer access-1", request.authorization, request.line)
            assertTrue(request.line == GET_USER || "&user_id=eq.${account.userId}&" in request.line, request.line)
        }
        assertEquals(emptyList(), server.violations)
    }

    // The read

    @Test
    fun `it reads the account, every tag and every letter not taken back, newest first, and writes nothing`() = runBlocking {
        val server = server(
            "tags" to (1..1200).map { tag(it) },
            "note_shares" to listOf(
                // Later by the clock, though its text sorts first.
                letter(1, "2026-12-01T09:00:00+00:00"),
                letter(2, "2026-12-01T09:00:00.5+00:00", expiresAt = "2026-11-01T00:00:00+00:00"),
                letter(3, "2026-12-03T00:00:00+00:00", revokedAt = "2026-12-04T00:00:00+00:00"),
                letter(4, "2026-11-30T00:00:00.123456+00:00"),
            ),
        )
        val gateway = server.signedIn()
        val metadata = server.account(account.name).metadata
        val read = gateway.accountExportReader.read(account.userId)
        assertEquals(EMAIL, read.email)
        assertNull(read.displayName)
        assertEquals((1..1200).map { "tag $it" }, read.tags.map { it.name })
        assertEquals(listOf("token-2", "token-1", "token-4"), read.letters.map { it.token })
        assertEquals("2026-11-01T00:00:00+00:00", read.letters.first().expiresAt)
        assertEquals(noteId(102).value, read.letters.first().noteId)
        assertEquals(emptyList(), server.violations)
        assertTrue(server.requests.drop(1).all { it.line.startsWith("GET ") })

        for ((stored, shown) in listOf(JsonPrimitive("Fake Name") to "Fake Name", JsonPrimitive("") to null, JsonNull to null)) {
            server.account(account.name).metadata = JsonObject(metadata + ("full_name" to stored))
            assertEquals(shown, gateway.accountExportReader.read(account.userId).displayName)
        }
    }
}
