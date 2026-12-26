package com.yidhan.supabase

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.MalformedRowException
import com.yidhan.core.library.ServerNoteRow
import com.yidhan.core.library.ServerTagRow
import com.yidhan.core.sync.LiveEvent
import com.yidhan.core.sync.LiveServer
import com.yidhan.core.sync.SessionEndedException
import com.yidhan.core.sync.SyncFailure
import com.yidhan.core.sync.SyncFailureException
import com.yidhan.core.vault.VaultProcedureException
import io.ktor.client.HttpClient
import io.ktor.client.engine.HttpClientEngine
import io.ktor.client.plugins.websocket.WebSockets
import io.ktor.client.plugins.websocket.webSocket
import io.ktor.websocket.Frame
import io.ktor.websocket.readText
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.buffer
import kotlinx.coroutines.flow.channelFlow
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** An open socket, as text messages. */
internal interface LiveSocket {
    suspend fun send(message: String)

    /** The next message, or null once the socket has closed. */
    suspend fun receive(): String?
}

/** Opens a socket for as long as [LiveConnector.connect]'s body runs. */
internal fun interface LiveConnector {
    suspend fun connect(body: suspend (LiveSocket) -> Unit)
}

internal class KtorLiveConnector(engine: HttpClientEngine, private val address: String) : LiveConnector {
    private val client by lazy {
        HttpClient(engine) {
            followRedirects = false
            install(WebSockets)
        }
    }

    override suspend fun connect(body: suspend (LiveSocket) -> Unit) = client.webSocket(address) {
        val session = this
        body(object : LiveSocket {
            override suspend fun send(message: String) = session.send(Frame.Text(message))

            override suspend fun receive(): String? {
                while (true) {
                    val frame = incoming.receiveCatching().getOrNull() ?: return null
                    if (frame is Frame.Text) return frame.readText()
                }
            }
        })
    }

    companion object {
        fun address(configuration: SupabaseConfiguration) =
            "wss://${configuration.host}/realtime/v1/websocket?apikey=${encoded(configuration.anonKey)}&vsn=1.0.0"
    }
}

/**
 * [LiveServer] over Supabase Realtime, with the messages supabase-js sends (Phoenix channels,
 * version 1.0.0). It has no key and reads ciphertext only.
 *
 * One channel for the three tables, where the web and the iPhone open three: the changes then
 * come in the order they were made. Row-level security decides which rows the server sends.
 *
 * Not `supabase-kt`'s client: see `DECISIONS.md`, 2026-12-26.
 */
internal class SupabaseLiveServer(private val connector: LiveConnector, private val requests: SyncRequests) : LiveServer {
    override val userId get() = requests.userId

    // Unlimited: a sync holds the changes back while it runs, and the socket must be read all the same.
    override fun events(): Flow<LiveEvent> = channelFlow {
        // Closed with the reason, not thrown: the changes read before it are then still delivered.
        close(stream { send(it) })
    }.buffer(Channel.UNLIMITED)

    /** Runs one stream and returns why it ended. */
    private suspend fun stream(emit: suspend (LiveEvent) -> Unit): Exception = try {
        // Asks about the account before a socket opens. The stream takes a token again: this one can run out meanwhile.
        requests.accessToken()
        connector.connect { socket -> LiveStream(socket, requests).run(emit) }
        ended()
    } catch (known: SyncFailureException) {
        known
    } catch (known: SessionEndedException) {
        known
    } catch (known: VaultProcedureException) {
        known
    } catch (_: CancellationException) {
        // Ktor's, for a socket that closed, unless this is the collector's.
        currentCoroutineContext().ensureActive()
        ended()
    } catch (_: Exception) {
        // No connection, or a refused one. The text can name the address, with the key in it.
        ended()
    }
}

private fun ended() = SyncFailureException(SyncFailure.noAnswer("The live stream ended"))

/** One stream on one socket, from the join to the end. It ends by throwing. */
private class LiveStream(private val socket: LiveSocket, private val requests: SyncRequests) {
    private val topic = "realtime:sync-${requests.userId}"
    private var sent = 0

    // Read and written by two coroutines, which can be on two threads.
    @Volatile
    private var isOpen = false

    /** The last heartbeat, until its answer comes. */
    @Volatile
    private var unanswered: String? = null

    private suspend fun send(topic: String, event: String, payload: JsonObject): String {
        val ref = "${++sent}"
        socket.send(
            buildJsonObject {
                put("topic", topic)
                put("event", event)
                put("payload", payload)
                put("ref", ref)
                if (topic == this@LiveStream.topic) put("join_ref", JOIN_REF)
            }.toString(),
        )
        return ref
    }

    suspend fun run(emit: suspend (LiveEvent) -> Unit): Unit = coroutineScope {
        var token = requests.accessToken()
        check(send(topic, "phx_join", join(token)) == JOIN_REF)
        launch {
            delay(JOIN_TIMEOUT)
            if (!isOpen) throw ended()
        }
        launch {
            while (true) {
                delay(HEARTBEAT)
                if (unanswered != null) throw ended()
                val next = requests.accessToken()
                if (next != token) send(topic, "access_token", JsonObject(mapOf("access_token" to JsonPrimitive(next))))
                token = next
                unanswered = "${sent + 1}"
                send("phoenix", "heartbeat", JsonObject(emptyMap()))
            }
        }
        while (true) {
            val message = parseObject(socket.receive() ?: throw ended()) ?: continue
            read(message)?.let { emit(it) }
        }
    }

    private fun join(token: String) = buildJsonObject {
        put(
            "config",
            buildJsonObject {
                put("broadcast", JsonObject(mapOf("ack" to JsonPrimitive(false), "self" to JsonPrimitive(false))))
                put("presence", JsonObject(mapOf("key" to JsonPrimitive(""), "enabled" to JsonPrimitive(false))))
                put("postgres_changes", JsonArray(listOf(changes("notes", isOwned = true), changes("tags", isOwned = true), changes("note_tags", isOwned = false))))
                put("private", false)
            },
        )
        put("access_token", token)
    }

    /** `note_tags` has no `user_id` to ask by. */
    private fun changes(table: String, isOwned: Boolean) = buildJsonObject {
        put("event", "*")
        put("schema", "public")
        put("table", table)
        if (isOwned) put("filter", "user_id=eq.${requests.userId}")
    }

    /** What the message says happened, or null when it is about the stream itself. */
    private fun read(message: JsonObject): LiveEvent? {
        val payload = message["payload"] as? JsonObject ?: return null
        val ref = message["ref"].text
        val isOk = payload["status"].text == "ok"
        when (message["event"].text) {
            "phx_reply" -> if (ref == unanswered) unanswered = null else if (ref == JOIN_REF && !isOk) throw ended()
            // The reply to the join comes before the server listens to the tables. This comes after.
            "system" -> if (payload["extension"].text == "postgres_changes") {
                if (!isOk) throw ended()
                if (!isOpen) return LiveEvent.Opened.also { isOpen = true }
            }
            "phx_close", "phx_error" -> if (message["topic"].text == topic) throw ended()
            "postgres_changes" -> return (payload["data"] as? JsonObject)?.let { change(it, requests.userId) }
        }
        return null
    }

    companion object {
        const val JOIN_REF = "1"
        val JOIN_TIMEOUT = 15.seconds

        /** supabase-js's. The server closes a socket that is silent for a minute. */
        val HEARTBEAT = 25.seconds
    }
}

/**
 * One change to a row. Null when it does not say which row, or does not read. The next pull
 * reads that row too. Every other check is the store's.
 */
internal fun change(data: JsonObject, userId: LowercaseUuid): LiveEvent? {
    val isDelete = data["type"].text == "DELETE"
    val new = data["record"].row
    // A delete carries the key columns only.
    val old = data["old_record"].row
    fun id(row: JsonObject, column: String) = row[column].text?.let(LowercaseUuid::parse)
    return try {
        when (data["table"].text) {
            "notes" -> if (isDelete) id(old, "id")?.let(LiveEvent::NoteDeleted) else LiveEvent.NoteChanged(ServerNoteRow.read(new))
            "tags" -> when {
                isDelete -> id(old, "id")?.let(LiveEvent::TagDeleted)
                id(new, "user_id") == userId -> LiveEvent.TagChanged(ServerTagRow.read(new))
                else -> null
            }
            "note_tags" -> (id(new, "note_id") ?: id(old, "note_id"))?.let(LiveEvent::LinksChanged)
            else -> null
        }
    } catch (_: MalformedRowException) {
        null
    }
}

private val JsonElement?.row: JsonObject get() = this as? JsonObject ?: JsonObject(emptyMap())
