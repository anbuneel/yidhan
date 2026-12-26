package com.yidhan.supabase

import com.yidhan.core.library.noteId
import com.yidhan.core.session.AuthGatewayException
import com.yidhan.core.store.TestAccountSetting
import com.yidhan.core.sync.LiveEvent
import com.yidhan.core.sync.SessionEndedException
import com.yidhan.core.sync.SyncFailureException
import com.yidhan.core.vault.VaultProcedureException
import com.yidhan.core.vault.webAccount
import io.ktor.client.engine.okhttp.OkHttp
import java.io.IOException
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.test.fail
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.take
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener

private val account get() = webAccount("migrated")
private val other get() = webAccount("migrated-other-user")
private val TOPIC = "realtime:sync-${account.userId}"

/** The live stream's messages, played by a fake socket and by a real one on this machine. */
@OptIn(ExperimentalCoroutinesApi::class)
class LiveServerTest {
    private val server = RecordingServer(account, other)
    private val storage = MemoryStorage()

    /** The far end of one socket. */
    private class Far : LiveSocket {
        val toPhone = Channel<String>(Channel.UNLIMITED)
        val fromPhone = CopyOnWriteArrayList<JsonObject>()
        var isClosed = false

        override suspend fun send(message: String) {
            if (isClosed) throw IOException("closed")
            fromPhone += Json.parseToJsonElement(message).jsonObject
        }

        override suspend fun receive(): String? = toPhone.receiveCatching().getOrNull()

        fun say(event: String, payload: String, ref: String? = null, topic: String = TOPIC) {
            toPhone.trySend("""{"event":"$event","payload":$payload,"ref":${ref?.let { "\"$it\"" }},"topic":"$topic"}""")
        }

        fun open() {
            say("phx_reply", """{"response":{"postgres_changes":[]},"status":"ok"}""", ref = "1")
            say("system", """{"channel":"sync","extension":"postgres_changes","message":"Subscribed to PostgreSQL","status":"ok"}""")
        }

        fun change(table: String, type: String, record: JsonObject? = null, old: JsonObject? = null) =
            say("postgres_changes", """{"data":{"columns":[],"commit_timestamp":"2026-12-26T09:00:00Z","errors":null,"old_record":$old,"record":$record,"schema":"public","table":"$table","type":"$type"},"ids":[1]}""")
    }

    private val far = Far()

    /** With the session that is stored now. */
    private fun live(connector: LiveConnector = LiveConnector { it(far) }) =
        SupabaseLiveServer(connector, SyncRequests(AuthSessions(AuthApi(CONFIGURATION, server.engine), storage) { server.nowSeconds }, account.userId))

    private suspend fun signedIn(connector: LiveConnector = LiveConnector { it(far) }): SupabaseLiveServer {
        server.gateway(storage).signIn(account.name, PASSWORD)
        return live(connector)
    }

    private fun obj(vararg fields: Pair<String, String?>) = JsonObject(fields.associate { (name, value) -> name to JsonPrimitive(value) })

    private val note = obj("id" to noteId(1).value, "user_id" to account.userId.value, "title" to "", "content" to "", "encrypted_payload" to "ZmFrZQ==", "encryption_iv" to "aXY=") +
        mapOf("encryption_version" to JsonPrimitive(1), "pinned" to JsonPrimitive(true), "deleted_at" to JsonNull) +
        obj("content_hash" to "fakehash", "created_at" to "2026-12-14T03:00:00.123456+00:00", "updated_at" to "2026-12-14T03:00:01.123456+00:00")

    // Where it should not fire

    @Test
    fun `an account that may not edit gets no stream`() {
        val gateway = server.gateway(storage)
        assertNull(gateway.liveServer(account.userId, TestAccountSetting(null)))
        assertNull(gateway.liveServer(account.userId, TestAccountSetting(other.userId)))
        assertNotNull(gateway.liveServer(account.userId, TestAccountSetting(account.userId)))
        assertEquals(emptyList(), server.lines)
    }

    @Test
    fun `nothing is sent when signed out or for another user`() = runTest {
        assertFailsWith<SessionEndedException> { live().events().first() }
        server.gateway(storage).signIn(other.name, PASSWORD)
        assertFailsWith<VaultProcedureException> { live().events().first() }
        assertEquals(emptyList(), far.fromPhone)
    }

    @Test
    fun `no socket opens while the account cannot be asked about`() = runTest {
        server.gateway(storage).signIn(account.name, PASSWORD)
        val sessions = AuthSessions(AuthApi(CONFIGURATION, server.engine), storage) { server.nowSeconds }
        sessions.beforeRequests = { throw AuthGatewayException(AuthGatewayException.Reason.NETWORK) }
        var sockets = 0
        val live = SupabaseLiveServer({ body -> sockets++; body(far) }, SyncRequests(sessions, account.userId))
        assertTrue(assertFailsWith<SyncFailureException> { live.events().first() }.failure.noAnswer)
        assertEquals(0, sockets)
        assertEquals(emptyList(), far.fromPhone)
    }

    @Test
    fun `a refused join, an error, a close or a silent server ends the stream`() {
        for ((name, end) in listOf<Pair<String, Far.() -> Unit>>(
            "refused" to { say("phx_reply", """{"response":{"reason":"fake"},"status":"error"}""", ref = "1") },
            "tables refused" to { say("system", """{"extension":"postgres_changes","message":"fake","status":"error"}""") },
            "channel error" to { open(); say("phx_error", "{}") },
            "channel closed" to { open(); say("phx_close", "{}") },
            "socket closed" to { open(); toPhone.close() },
            "never opens" to { say("phx_reply", """{"response":{},"status":"ok"}""", ref = "1") },
            "no heartbeat back" to { open() },
        )) runTest {
            val far = Far().apply(end)
            val events = mutableListOf<LiveEvent>()
            val failure = assertFailsWith<SyncFailureException>(name) {
                signedIn { it(far) }.events().collect { events += it }
            }.failure
            assertTrue(failure.noAnswer, name)
            assertEquals(if (name.contains("refused") || name == "never opens") emptyList() else listOf<LiveEvent>(LiveEvent.Opened), events, name)
        }
    }

    @Test
    fun `a connection that fails is no answer, and its address is not in the error`() = runTest {
        for (error in listOf(IOException("wss://host?apikey=fake"), IllegalStateException("fake"), CancellationException("the socket's own"))) {
            val failure = assertFailsWith<SyncFailureException> { signedIn { throw error }.events().first() }
            assertTrue(failure.failure.noAnswer)
            assertFalse("apikey" in failure.stackTraceToString())
        }
    }

    @Test
    fun `a change that names no row, or a stranger's tag, is dropped`() = runTest {
        far.open()
        far.toPhone.trySend("not json")
        far.toPhone.trySend("[]")
        far.say("presence_state", "{}")
        far.say("phx_close", "{}", topic = "realtime:other")
        // The server sends an empty record when the policy hides the row.
        far.change("notes", "INSERT", obj())
        far.change("notes", "UPDATE", JsonObject(note + ("pinned" to JsonPrimitive("t"))))
        far.change("notes", "DELETE", old = JsonObject(mapOf("id" to JsonPrimitive(4))))
        far.change("tags", "INSERT", obj("id" to noteId(5).value, "name" to "Work", "user_id" to other.userId.value))
        far.change("tags", "INSERT", obj("id" to noteId(5).value, "name" to "Work"))
        far.change("note_tags", "DELETE", old = obj("tag_id" to noteId(5).value))
        far.change("note_shares", "INSERT", obj("id" to noteId(5).value))
        far.change("notes", "DELETE", old = obj("id" to noteId(9).value))
        assertEquals(listOf(LiveEvent.Opened, LiveEvent.NoteDeleted(noteId(9))), signedIn().events().take(2).toList())
    }

    // The stream

    @Test
    fun `it asks for the three tables of one user, with the token and nothing else`() = runTest {
        far.open()
        assertEquals(LiveEvent.Opened, signedIn().events().first())
        val join = far.fromPhone.single()
        assertEquals(listOf(TOPIC, "phx_join", "1", "1"), listOf("topic", "event", "ref", "join_ref").map { join[it].text })
        val payload = join.getValue("payload").jsonObject
        assertEquals("access-1", payload["access_token"].text)
        val tables = (payload.getValue("config").jsonObject.getValue("postgres_changes") as JsonArray).map { it.jsonObject }
        val own = "user_id=eq.${account.userId}"
        assertEquals(listOf("notes" to own, "tags" to own, "note_tags" to null), tables.map { it["table"].text!! to it["filter"].text })
        for (secret in secretSpellings(account)) assertFalse(secret in join.toString())
        assertEquals(1, server.lines.size)
    }

    @Test
    fun `each change comes in order, with its row as sent`() = runTest {
        far.open()
        far.change("notes", "INSERT", JsonObject(note), obj())
        far.change("notes", "UPDATE", JsonObject(note - "encrypted_payload"), obj("id" to noteId(1).value))
        far.change("tags", "UPDATE", obj("id" to noteId(5).value, "name" to "Work", "color" to "gold", "user_id" to account.userId.value.uppercase(), "updated_at" to "2026-12-14T03:00:01+00:00"))
        far.change("note_tags", "INSERT", obj("note_id" to noteId(1).value, "tag_id" to noteId(5).value))
        far.change("note_tags", "DELETE", old = obj("note_id" to noteId(2).value, "tag_id" to noteId(5).value))
        far.change("tags", "DELETE", old = obj("id" to noteId(5).value))
        far.change("notes", "DELETE", old = obj("id" to noteId(1).value))
        val events = signedIn().events().take(8).toList().drop(1)
        val row = (events[0] as LiveEvent.NoteChanged).row
        assertEquals(account.userId.value, row.userId)
        assertEquals("2026-12-14T03:00:01.123456+00:00", row.updatedAt)
        assertEquals(1 to true, row.fields.encryptionVersion to row.pinned)
        assertNull((events[1] as LiveEvent.NoteChanged).row.fields.encryptedPayload)
        assertEquals("Work", (events[2] as LiveEvent.TagChanged).row.name)
        assertEquals(
            listOf(LiveEvent.LinksChanged(noteId(1)), LiveEvent.LinksChanged(noteId(2)), LiveEvent.TagDeleted(noteId(5)), LiveEvent.NoteDeleted(noteId(1))),
            events.drop(3),
        )
    }

    @Test
    fun `changes that come while the reader is busy are kept`() = runTest {
        far.open()
        repeat(500) { far.change("notes", "DELETE", old = obj("id" to noteId(it).value)) }
        far.toPhone.close()
        val events = mutableListOf<LiveEvent>()
        assertFailsWith<SyncFailureException> {
            signedIn().events().collect {
                if (events.isEmpty()) delay(10.seconds)
                events += it
            }
        }
        assertEquals(501, events.size)
    }

    private fun sent(event: String) = far.fromPhone.toList().filter { it["event"].text == event }

    /** The token is read on another thread, which the test's clock does not know of. */
    private fun TestScope.until(condition: () -> Boolean) {
        repeat(2_000) {
            runCurrent()
            if (condition()) return
            Thread.sleep(5)
        }
        fail("It did not happen")
    }

    @Test
    fun `it says it is there every 25 seconds, and passes on a new token`() = runTest {
        far.open()
        val live = signedIn()
        val job = backgroundScope.launch { live.events().collect { } }
        until { sent("phx_join").isNotEmpty() }
        for (beat in 1..3) {
            advanceTimeBy(25.seconds)
            until { sent("heartbeat").size == beat }
            val last = sent("heartbeat").last()
            assertEquals("phoenix" to null, last["topic"].text to last["join_ref"].text)
            far.say("phx_reply", """{"response":{},"status":"ok"}""", ref = last["ref"].text, topic = "phoenix")
            // The token runs out between the second and the third.
            if (beat == 2) server.nowSeconds += RecordingServer.LIFETIME
        }
        val renewed = sent("access_token").single()
        assertEquals(TOPIC, renewed["topic"].text)
        assertEquals("access-2", renewed.getValue("payload").jsonObject["access_token"].text)
        job.cancelAndJoin()
        advanceTimeBy(100.seconds)
        assertEquals(3, sent("heartbeat").size)
    }

    /** Ktor and OkHttp for real, against a server on this machine. */
    @Test
    fun `over a real socket it opens, reads, ends with the server and closes with the reader`() = runBlocking {
        MockWebServer().use { local ->
            val sockets = Channel<WebSocket>(Channel.UNLIMITED)
            val closed = Channel<Unit>(Channel.UNLIMITED)
            val upgrade = MockResponse.Builder().webSocketUpgrade(object : WebSocketListener() {
                override fun onOpen(webSocket: WebSocket, response: Response) {
                    sockets.trySend(webSocket)
                }

                override fun onMessage(webSocket: WebSocket, text: String) {
                    if ("phx_join" !in text) return
                    webSocket.send("""{"event":"system","payload":{"extension":"postgres_changes","status":"ok"},"ref":null,"topic":"$TOPIC"}""")
                    webSocket.send("""{"event":"postgres_changes","payload":{"data":{"table":"notes","type":"INSERT","record":${JsonObject(note + ("encrypted_payload" to JsonPrimitive("A".repeat(600_000))))}}},"topic":"$TOPIC"}""")
                }

                override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                    webSocket.close(code, null)
                    closed.trySend(Unit)
                }
            }).build()
            repeat(2) { local.enqueue(upgrade) }
            local.enqueue(MockResponse(code = 403))
            local.start()
            val connector = KtorLiveConnector(OkHttp.create(), "ws://${local.hostName}:${local.port}/realtime/v1/websocket?apikey=k&vsn=1.0.0")
            val live = signedIn(connector)
            withTimeout(30.seconds) {
                val events = live.events().take(2).toList()
                assertEquals(600_000, (events[1] as LiveEvent.NoteChanged).row.fields.encryptedPayload?.length)
                sockets.receive()
                closed.receive()

                val ended = async { runCatching { live.events().collect { } }.exceptionOrNull() }
                sockets.receive().close(1001, "going away")
                assertTrue(ended.await() is SyncFailureException)

                assertFailsWith<SyncFailureException> { live.events().collect { } }
            }
            assertEquals("/realtime/v1/websocket?apikey=k&vsn=1.0.0", local.takeRequest().target)
        }
    }

    @Test
    fun `the address is the project's, with the public key encoded`() {
        assertEquals("wss://abcd.supabase.co/realtime/v1/websocket?apikey=a%2Bb&vsn=1.0.0", KtorLiveConnector.address(SupabaseConfiguration.of("abcd.supabase.co", "a+b")!!))
    }

    private companion object {
        val CONFIGURATION = SupabaseConfiguration.of(RecordingServer.HOST, "fake-anon-key")!!
    }
}
