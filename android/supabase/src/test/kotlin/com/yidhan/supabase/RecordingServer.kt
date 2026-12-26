package com.yidhan.supabase

import com.yidhan.core.session.AppSession
import com.yidhan.core.vault.AccountVector
import com.yidhan.core.vault.PassphraseUnlock
import com.yidhan.core.vault.vaultDerivation
import io.ktor.client.engine.mock.MockEngine
import io.ktor.client.engine.mock.respond
import io.ktor.client.request.HttpRequestData
import io.ktor.content.TextContent
import io.ktor.http.HttpHeaders
import io.ktor.http.HttpStatusCode
import io.ktor.http.Url
import io.ktor.http.headersOf
import java.io.IOException
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CoroutineScope
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

// Every email, password, passphrase, token and id here is fake.

const val PASSWORD = "fake-password"

/** One request as it went out. */
class Recorded(val line: String, val authorization: String?, val headers: String, val body: String) {
    /** A write to the notes, the tags or their links. */
    val isTableWrite get() = Regex("(POST|PATCH|DELETE) /rest/v1/(notes|tags|note_tags)(\\?.*)?").matches(line)

    /** The table a `GET` reads, or null for any other request. */
    val table get() = Regex("GET /rest/v1/(\\w+)\\?.*").matchEntire(line)?.groupValues?.get(1)

    override fun toString() = line
}

/** An answer the test chooses in place of the server's own. */
sealed interface Scripted {
    class Reply(val status: Int, val code: String = "", val message: String = "") : Scripted
    data object NoConnection : Scripted

    /** The server does the work, and the answer is lost. */
    data object LoseTheAnswer : Scripted

    /** The server says 200 and does nothing. */
    data object PretendOnly : Scripted
}

/**
 * A Supabase project in memory, its auth server and its tables, behind the real gateway. Every request the gateway sends
 * is recorded here and none reaches a network. What a client that only reads may send is a
 * list: a request that is not on it is a violation, is refused, and shows in [violations].
 * A test that means to write sets [writesAllowed].
 */
class RecordingServer(vararg accounts: AccountVector) {
    class Account(val userId: String, var metadata: JsonObject) {
        /** Rows by table, in any order. */
        val tables = mutableMapOf<String, List<JsonObject>>()
    }

    /** By email, which is the test account's name. */
    private val accounts = accounts.associate { it.name to Account(it.userId.value, it.metadata) }
    private val accessTokens = mutableMapOf<String, Account>()
    private val refreshTokens = mutableMapOf<String, Account>()
    private var issued = 0
    private val scripts = mutableMapOf<String, ArrayDeque<Scripted>>()
    private val recorded = mutableListOf<Recorded>()

    var nowSeconds = 1_800_000_000L
    var writesAllowed = false
    val violations = mutableListOf<String>()

    /** Answers a write to a table. Without it, such a request is a violation. */
    var onTableWrite: ((Recorded) -> Pair<Int, JsonElement>)? = null

    /** Runs before a request is answered, outside the server's lock. */
    var before: suspend (Recorded) -> Unit = {}

    val requests: List<Recorded> @Synchronized get() = recorded.toList()
    val lines get() = requests.map { it.line }

    fun account(name: String) = accounts.getValue(name)

    /** How the next requests with this [line], or for this table, are answered, in order. */
    @Synchronized
    fun script(line: String, vararg replies: Scripted) {
        scripts.getOrPut(line, ::ArrayDeque).addAll(replies)
    }

    /** Ends every session of the account, as a sign-out on another device does. */
    @Synchronized
    fun revoke(name: String, accessOnly: Boolean = false) {
        accessTokens.values.removeAll { it === account(name) }
        if (!accessOnly) refreshTokens.values.removeAll { it === account(name) }
    }

    private val engine = MockEngine { request ->
        val seen = record(request)
        before(seen)
        val (status, body) = answer(seen)
        respond(body.toString(), HttpStatusCode.fromValue(status), headersOf(HttpHeaders.ContentType, "application/json"))
    }

    @Synchronized
    private fun record(request: HttpRequestData): Recorded {
        check(request.url.host == HOST && request.url.protocol.name == "https") { "a request to ${request.url.host}" }
        val content = request.body
        return Recorded(
            "${request.method.value} ${request.url.encodedPathAndQuery}",
            request.headers[HttpHeaders.Authorization],
            request.headers.toString(),
            (content as? TextContent)?.text.orEmpty(),
        ).also {
            recorded += it
            val isAllowedWrite = (writesAllowed && it.line == PUT_USER) || (onTableWrite != null && it.isTableWrite)
            if (it.line !in READ_ONLY && it.table !in TABLES && !isAllowedWrite) violations += it.line
        }
    }

    @Synchronized
    private fun answer(request: Recorded): Pair<Int, JsonElement> {
        if (request.line in violations) return error(403, "violation", "refused by the recorder")
        return when (val script = scripts[request.table ?: request.line]?.removeFirstOrNull()) {
            is Scripted.Reply -> error(script.status, script.code, script.message)
            Scripted.NoConnection -> throw IOException("no connection to $HOST")
            Scripted.LoseTheAnswer -> {
                serve(request)
                throw IOException("the answer was lost")
            }
            Scripted.PretendOnly -> 200 to JsonObject(emptyMap())
            null -> serve(request)
        }
    }

    private fun serve(request: Recorded): Pair<Int, JsonElement> {
        val body = if (request.body.isEmpty()) JsonObject(emptyMap()) else Json.parseToJsonElement(request.body).jsonObject
        val bearer = accessTokens[request.authorization?.removePrefix("Bearer ")]
        return when (request.line) {
            SIGN_IN -> {
                val account = accounts[body.getValue("email").jsonPrimitive.content]
                if (account == null || body.getValue("password").jsonPrimitive.content != PASSWORD) {
                    error(400, "invalid_credentials", "Invalid login credentials")
                } else {
                    issue(account)
                }
            }
            REFRESH -> refreshTokens.remove(body.getValue("refresh_token").jsonPrimitive.content)?.let(::issue)
                ?: error(400, "refresh_token_not_found", "Invalid Refresh Token: Refresh Token Not Found")
            GET_USER -> bearer?.let { 200 to user(it) } ?: error(403, "bad_jwt", "invalid JWT")
            PUT_USER -> bearer?.let {
                it.metadata = JsonObject((it.metadata + body.getValue("data").jsonObject).filterValues { value -> value !is JsonNull })
                200 to user(it)
            } ?: error(403, "bad_jwt", "invalid JWT")
            LOGOUT -> bearer?.let { account ->
                accessTokens.values.removeAll { it === account }
                refreshTokens.values.removeAll { it === account }
                204 to JsonObject(emptyMap())
            } ?: error(403, "bad_jwt", "invalid JWT")
            else -> when {
                bearer == null -> error(401, "PGRST301", "JWT expired")
                request.isTableWrite -> checkNotNull(onTableWrite)(request)
                else -> 200 to JsonArray(rows(bearer.tables[request.table].orEmpty(), request.line))
            }
        }
    }

    /** PostgREST for the pull's queries. An unknown parameter fails the test. */
    private fun rows(stored: List<JsonObject>, line: String): List<JsonObject> {
        val query = Url("https://$HOST${line.removePrefix("GET ")}").parameters
        // The rows with these values, read without an order or a limit.
        if ("limit" !in query.names()) {
            val wanted = query.entries().filter { it.key != "select" }.associate { it.key to it.value.single().removePrefix("eq.") }
            return stored.filter { row -> wanted.all { (column, value) -> row.getValue(column).jsonPrimitive.content == value } }
        }
        val order = query["order"].orEmpty().split(",").map { it.removeSuffix(".asc") }
        fun JsonObject.key() = order.joinToString("|") { getValue(it).jsonPrimitive.content }
        var after = ""
        for ((name, values) in query.entries()) when (name) {
            "select", "order", "limit" -> Unit
            "id" -> after = values.single().removePrefix("gt.")
            "or" -> after = checkNotNull(Regex("""\(note_id\.gt\.(.+),and\(note_id\.eq\.\1,tag_id\.gt\.(.+)\)\)""").matchEntire(values.single()))
                .destructured.let { (note, tag) -> "$note|$tag" }
            else -> error("unknown parameter $name")
        }
        // As the project is set up, never more than 1000 at once.
        val limit = minOf(checkNotNull(query["limit"]).toInt(), 1000)
        return stored.sortedBy { it.key() }.filter { it.key() > after }.take(limit)
    }

    private fun issue(account: Account): Pair<Int, JsonElement> {
        issued++
        accessTokens["access-$issued"] = account
        refreshTokens["refresh-$issued"] = account
        return 200 to JsonObject(
            mapOf(
                "access_token" to JsonPrimitive("access-$issued"),
                "refresh_token" to JsonPrimitive("refresh-$issued"),
                "token_type" to JsonPrimitive("bearer"),
                "expires_in" to JsonPrimitive(LIFETIME),
                "user" to user(account),
            ),
        )
    }

    private fun user(account: Account) =
        JsonObject(mapOf("id" to JsonPrimitive(account.userId.uppercase()), "user_metadata" to account.metadata))

    private fun error(status: Int, code: String, message: String) =
        status to JsonObject(mapOf("code" to JsonPrimitive(code), "message" to JsonPrimitive(message)))

    fun gateway(storage: SessionStorage = MemoryStorage()) =
        SupabaseAuthGateway(checkNotNull(SupabaseConfiguration.of(HOST, "fake-anon-key")), storage, engine) { nowSeconds }

    companion object {
        const val HOST = "recorder.example.test"
        const val LIFETIME = 3600L
        const val SIGN_IN = "POST /auth/v1/token?grant_type=password"
        const val REFRESH = "POST /auth/v1/token?grant_type=refresh_token"
        const val GET_USER = "GET /auth/v1/user"
        const val PUT_USER = "PUT /auth/v1/user"
        const val LOGOUT = "POST /auth/v1/logout?scope=global"
        private val TABLES = setOf("notes", "tags", "note_tags", "schema_version")
        private val READ_ONLY = setOf(SIGN_IN, REFRESH, GET_USER, LOGOUT)
    }
}

class MemoryStorage(@Volatile var text: String? = null) : SessionStorage {
    override fun load() = text
    override fun save(text: String) {
        this.text = text
    }
    override fun delete() {
        text = null
    }
}

private val unlock = PassphraseUnlock(vaultDerivation)

/** The app's own session over [gateway], with the real unlock. */
fun CoroutineScope.appSession(gateway: SupabaseAuthGateway, now: () -> Duration = { 0.seconds }) =
    AppSession(gateway, this, unlock::unlock, now, { vaultDerivation })
