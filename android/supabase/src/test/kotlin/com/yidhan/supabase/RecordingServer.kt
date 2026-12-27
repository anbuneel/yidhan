package com.yidhan.supabase

import com.yidhan.core.biometric.BiometricStore
import com.yidhan.core.library.LibraryTime
import com.yidhan.core.session.AccountData
import com.yidhan.core.session.AppSession
import com.yidhan.core.session.MemoryOAuthRequestStore
import com.yidhan.core.session.OAuthRequestStore
import com.yidhan.core.vault.AccountVector
import com.yidhan.core.vault.KeyRecordStorage
import com.yidhan.core.vault.MovedMarker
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
import java.security.MessageDigest
import java.time.Instant
import java.util.Base64
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.job
import kotlinx.coroutines.joinAll
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull

// Every email, password, passphrase, token and id here is fake.

const val PASSWORD = "fake-password"

/** One request as it went out. */
class Recorded(val line: String, val authorization: String?, val headers: String, val body: String) {
    /** A write to the notes, the tags, their links or the letters. */
    val isTableWrite get() = Regex("(POST|PATCH|DELETE) /rest/v1/(notes|tags|note_tags|note_shares)(\\?.*)?").matches(line)

    /** A setup, or a change to the account's key records. */
    val isVaultWrite get() = Regex("(POST|PATCH) /rest/v1/account_vaults\\?.*").matches(line)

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
 * A Supabase project in memory, its auth server and its tables, behind the real gateway. The key records
 * are in `account_vaults`, with the rules of the real table. Every request the gateway sends
 * is recorded here and none reaches a network. What a client that only reads may send is a
 * list: a request that is not on it is a violation, is refused, and shows in [violations].
 * A test that means to write sets [writesAllowed], and one about deletion [deletionAllowed].
 */
class RecordingServer(vararg accounts: AccountVector) {
    class Account(val userId: String, stored: JsonObject) {
        private val isSetUp = "encryption_salt" in stored

        /**
         * `user_metadata`. For an account that is set up it holds what migration B leaves there, so a
         * client that still reads its keys here opens nothing.
         */
        var metadata = if (isSetUp) MovedMarker.fields else stored

        /** Its row in `account_vaults`, or null. Setting `data` is another device's write: the revision moves. */
        var vault: JsonObject? = stored.takeIf { isSetUp }
            set(value) {
                field = value
                revision++
            }
        var revision = 1L
            private set

        internal fun write(data: JsonObject, isInsert: Boolean) {
            if (isInsert) revision = 0
            vault = data
        }

        /** How it signs in, as the auth server says. */
        var provider = "email"

        /** Its row in `account_deletion_requests`. */
        var deletion: JsonObject? = null

        /** Tokens `confirm-sensitive-action` gave out and nobody has used. */
        val confirmations = mutableSetOf<String>()

        /** Rows by table, in any order. */
        val tables = mutableMapOf<String, List<JsonObject>>()
    }

    /** By email, which is the test account's name. */
    private val accounts = accounts.associate { it.name to Account(it.userId.value, it.metadata) }
    private val accessTokens = mutableMapOf<String, Account>()
    private val refreshTokens = mutableMapOf<String, Account>()
    private class Flow(val account: Account, val challenge: String)

    /** Codes not used yet. */
    private val flows = mutableMapOf<String, Flow>()
    private var issued = 0
    private val scripts = mutableMapOf<String, ArrayDeque<Scripted>>()
    private val recorded = mutableListOf<Recorded>()

    var nowSeconds = 1_800_000_000L

    /** Runs when the app looks at a token's end: it has the token then, and has not sent it yet. */
    @Volatile
    var onClock: () -> Unit = {}
    var writesAllowed = false
    var deletionAllowed = false
    val violations = mutableListOf<String>()

    /** Answers a write to a table. Without it, such a request is a violation. */
    var onTableWrite: ((Recorded) -> Pair<Int, JsonElement>)? = null

    /** Runs before a request is answered, outside the server's lock. */
    var before: suspend (Recorded) -> Unit = {}

    val requests: List<Recorded> @Synchronized get() = recorded.toList()
    val lines get() = requests.map { it.line }

    fun account(name: String) = accounts.getValue(name)

    /** How the next requests with this [line], or for this table, or [WRITE_VAULT], are answered, in order. */
    @Synchronized
    fun script(line: String, vararg replies: Scripted) {
        scripts.getOrPut(line, ::ArrayDeque).addAll(replies)
    }

    /**
     * The browser's part: opens the authorize address, signs in as [name] with the provider, and
     * returns the callback the auth server sends the browser to.
     */
    @Synchronized
    fun browse(authorizeUrl: String, name: String): String {
        val url = Url(authorizeUrl)
        check(url.host == HOST && url.encodedPath == "/auth/v1/authorize") { "not the authorize page" }
        check(url.parameters["redirect_to"] == "com.yidhan.app://auth-callback") { "the server would refuse the redirect" }
        check(url.parameters["code_challenge_method"] == "s256")
        check(url.parameters["provider"] in setOf("google", "github"))
        val code = "00000000-0000-4000-8000-${(flows.size + issued + 1).toString().padStart(12, '0')}"
        flows[code] = Flow(account(name), checkNotNull(url.parameters["code_challenge"]))
        return "com.yidhan.app://auth-callback?code=$code"
    }

    private fun s256(verifier: String) =
        Base64.getUrlEncoder().withoutPadding().encodeToString(MessageDigest.getInstance("SHA-256").digest(verifier.toByteArray()))

    /** Ends every session of the account, as a sign-out on another device does. */
    @Synchronized
    fun revoke(name: String, accessOnly: Boolean = false) {
        accessTokens.values.removeAll { it === account(name) }
        if (!accessOnly) refreshTokens.values.removeAll { it === account(name) }
    }

    internal val engine = MockEngine { request ->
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
            // Into `user_metadata` goes the marker, and nothing else ever.
            val isVaultWrite = it.isVaultWrite || (it.line == PUT_USER && it.body == """{"data":${MovedMarker.fields}}""")
            val isAllowed = it.line in READ_ONLY || it.table in TABLES || (writesAllowed && isVaultWrite) ||
                (deletionAllowed && (it.line in DELETION || it.line.startsWith(DELETION_STATUS))) ||
                (onTableWrite != null && it.isTableWrite)
            if (!isAllowed) violations += it.line
        }
    }

    @Synchronized
    private fun answer(request: Recorded): Pair<Int, JsonElement> {
        if (request.line in violations) return error(403, "violation", "refused by the recorder")
        return when (val script = scripts[if (request.isVaultWrite) WRITE_VAULT else request.table ?: request.line]?.removeFirstOrNull()) {
            is Scripted.Reply -> error(script.status, script.code, script.message)
            Scripted.NoConnection -> throw IOException("no connection to $HOST")
            Scripted.LoseTheAnswer -> {
                serve(request)
                throw IOException("the answer was lost")
            }
            // A write that changed no row, as far as the answer says.
            Scripted.PretendOnly -> 200 to if (request.isVaultWrite) JsonArray(emptyList()) else JsonObject(emptyMap())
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
            EXCHANGE -> {
                // As the real server: the code works once, and only with its own verifier.
                val flow = flows.remove(body.getValue("auth_code").jsonPrimitive.content)
                val verifier = body.getValue("code_verifier").jsonPrimitive.content
                when {
                    flow == null -> error(404, "flow_state_not_found", "invalid flow state, no valid flow state found")
                    flow.challenge != s256(verifier) -> error(400, "bad_code_verifier", "code challenge does not match previously saved code verifier")
                    else -> issue(flow.account)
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
            in DELETION -> bearer?.let { serveDeletion(request.line, it, body) } ?: error(401, "", "Authentication required")
            // RLS shows an account its own row only.
            "$DELETION_STATUS${bearer?.userId}" -> 200 to JsonArray(listOfNotNull(bearer?.deletion))
            else -> when {
                bearer == null -> error(401, "PGRST301", "JWT expired")
                request.isTableWrite -> checkNotNull(onTableWrite)(request)
                request.isVaultWrite -> writeVault(bearer, request, body)
                request.table == VAULTS -> {
                    val query = Url("https://$HOST${request.line.removePrefix("GET ")}").parameters
                    check(query.names() == setOf("select", "user_id") && query["select"] == VAULT_ROW)
                    // RLS shows an account its own row only.
                    200 to JsonArray(listOfNotNull(vaultRow(bearer).takeIf { query["user_id"] == "eq.${bearer.userId}" }))
                }
                else -> 200 to JsonArray(rows(bearer.tables[request.table].orEmpty(), request.line))
            }
        }
    }

    private fun vaultRow(account: Account) = account.vault?.let {
        JsonObject(mapOf("user_id" to JsonPrimitive(account.userId), "data" to it, "revision" to JsonPrimitive(account.revision)))
    }

    /** `add_account_vaults.sql`: the column grants, the two triggers, the check and the primary key, in Postgres's order. */
    private fun writeVault(account: Account, request: Recorded, body: JsonObject): Pair<Int, JsonElement> {
        fun refused(message: String) = error(400, "23514", "account_vaults: $message")
        val (method, address) = request.line.split(" ", limit = 2)
        val query = Url("https://$HOST$address").parameters
        check(query["select"] == VAULT_ROW)
        val isInsert = method == "POST"
        if (!(if (isInsert) setOf("data") else setOf("data", "revision")).containsAll(body.keys)) return error(403, "42501", "permission denied for table account_vaults")
        val stored = account.vault
        val sent = body["data"] as? JsonObject
        val salt = sent?.get("encryption_salt")?.let { (it as? JsonPrimitive)?.takeIf(JsonPrimitive::isString)?.content }
        val hasShape = sent != null && !salt.isNullOrEmpty() && salt != MovedMarker.SALT && sent.toString().length <= 16_384
        if (isInsert) {
            check(query.names() == setOf("select"))
            if (stored == null && MovedMarker.saysSetUp(account.metadata)) return refused("this account already has a key in user_metadata")
            if (!hasShape) return refused("account_vaults_shape")
            if (stored != null) return error(409, "23505", "duplicate key value violates unique constraint \"account_vaults_pkey\"")
        } else {
            check(query.names() == setOf("select", "user_id", "revision")) { "an update names the revision it read" }
            // Not the reader's own row, or not the revision it read: no row matches.
            if (stored == null || query["user_id"] != "eq.${account.userId}" || query["revision"] != "eq.${account.revision}") return 200 to JsonArray(emptyList())
            if (body["revision"]?.jsonPrimitive?.longOrNull != account.revision + 1) return refused("stale revision")
            val before = stored["vault"] as? JsonObject
            val after = sent?.get("vault") as? JsonObject
            if (before != null && after == null) return refused("the vault cannot be removed")
            fun counter(vault: JsonObject?, name: String) =
                ((if (name == "recoveryVersion") vault?.get("recoveryWrap") as? JsonObject else vault)?.get(name) as? JsonPrimitive)?.takeUnless { it.isString }?.longOrNull
            for (name in listOf("wrapVersion", "keyCheckVersion", "recoveryVersion")) {
                val old = counter(before, name) ?: continue
                if ((counter(after, name) ?: -1) < old) return refused("$name cannot go down")
            }
            if (!hasShape) return refused("account_vaults_shape")
        }
        account.write(checkNotNull(sent), isInsert)
        return (if (isInsert) 201 else 200) to JsonArray(listOfNotNull(vaultRow(account)))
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
        var since: Instant? = null
        fun JsonObject.key() = order.joinToString("|") { getValue(it).jsonPrimitive.content }
        var after = ""
        for ((name, values) in query.entries()) when (name) {
            "select", "order", "limit" -> Unit
            // Rows here are the account's own unless a test puts in others, to see them refused.
            "user_id" -> check(values.single().startsWith("eq."))
            "revoked_at" -> check(values.single() == "is.null")
            "note_id" -> check(values.single().startsWith("eq."))
            "tag_id" -> after = values.single().removePrefix("gt.")
            "id" -> after = values.single().removePrefix("gt.")
            "updated_at" -> since = checkNotNull(LibraryTime.parse(values.single().removePrefix("gt.")))
            // The rows after a pair of columns. A time is in quotes, as PostgREST needs for its dots and colons.
            "or" -> after = checkNotNull(Regex("""\((\w+)\.gt\.("?)(.+)\2,and\(\1\.eq\.\2\3\2,(\w+)\.gt\.(.+)\)\)""").matchEntire(values.single()))
                .destructured.let { (first, quote, one, second, two) ->
                    check(listOf(first, second) == order && quote.isEmpty() == (first == "note_id"))
                    "$one|$two"
                }
            else -> error("unknown parameter $name")
        }
        // As the project is set up, never more than 1000 at once.
        val limit = minOf(checkNotNull(query["limit"]).toInt(), 1000)
        val note = query["note_id"]?.removePrefix("eq.")
        return stored.filter { note == null || it.getValue("note_id").jsonPrimitive.content == note }.filter { "revoked_at" !in query || (it["revoked_at"] ?: JsonNull) is JsonNull }
            .filter { since == null || LibraryTime.parse(it.getValue("updated_at").jsonPrimitive.content)!! > since }
            .sortedBy { it.key() }.filter { it.key() > after }.take(limit)
    }

    /** `confirm-sensitive-action`, and the two database functions of `add_account_deletion_workflow.sql`. */
    private fun serveDeletion(line: String, account: Account, body: JsonObject): Pair<Int, JsonElement> {
        fun sent(field: String) = body[field]?.jsonPrimitive?.content
        fun row(status: String, cancelledAt: String?) = JsonObject(
            mapOf(
                "user_id" to JsonPrimitive(account.userId),
                "status" to JsonPrimitive(status),
                "release_at" to JsonPrimitive("2027-01-09T10:00:00.123456+00:00"),
                "cancelled_at" to JsonPrimitive(cancelledAt),
            ),
        )
        return when (line) {
            CONFIRM -> {
                check(sent("action") == "account_deletion")
                val isRight = when (sent("method")) {
                    "email_otp_start" -> return 200 to JsonObject(mapOf("otpSent" to JsonPrimitive(true)))
                    "email_otp_verify" -> sent("otp") == EMAILED_CODE
                    else -> sent("password") == PASSWORD && account.provider == "email"
                }
                if (!isRight) return 401 to JsonObject(mapOf("error" to JsonPrimitive("Verification failed")))
                val token = "confirmation-token-of-at-least-32-characters-${++issued}"
                account.confirmations += token
                200 to JsonObject(mapOf("confirmationToken" to JsonPrimitive(token), "expiresAt" to JsonPrimitive("2026-12-26T10:10:00.000Z")))
            }
            REQUEST_DELETION -> if (account.confirmations.remove(sent("confirmation_token"))) {
                200 to row("pending", null).also { account.deletion = it }
            } else {
                error(403, "42501", "Fresh confirmation is required to request account deletion.")
            }
            else -> {
                // `RETURN NULL` for a row type is a row of nulls.
                val before = account.deletion
                if (before != null) account.deletion = row("cancelled", "2026-12-26T10:00:00+00:00")
                200 to (account.deletion ?: JsonObject(row("", null).mapValues { JsonNull }))
            }
        }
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
        JsonObject(
            mapOf(
                "id" to JsonPrimitive(account.userId.uppercase()),
                "email" to JsonPrimitive(EMAIL),
                "app_metadata" to JsonObject(mapOf("provider" to JsonPrimitive(account.provider))),
                "identities" to JsonArray(listOf(JsonObject(mapOf("provider" to JsonPrimitive(account.provider))))),
                "user_metadata" to account.metadata,
            ),
        )

    private fun error(status: Int, code: String, message: String) =
        status to JsonObject(mapOf("code" to JsonPrimitive(code), "message" to JsonPrimitive(message)))

    fun gateway(storage: SessionStorage = MemoryStorage()) =
        SupabaseAuthGateway(checkNotNull(SupabaseConfiguration.of(HOST, "fake-anon-key")), storage, engine) { onClock(); nowSeconds }

    companion object {
        const val HOST = "recorder.example.test"
        const val LIFETIME = 3600L
        const val SIGN_IN = "POST /auth/v1/token?grant_type=password"
        const val EXCHANGE = "POST /auth/v1/token?grant_type=pkce"
        const val REFRESH = "POST /auth/v1/token?grant_type=refresh_token"
        const val GET_USER = "GET /auth/v1/user"
        const val PUT_USER = "PUT /auth/v1/user"
        const val VAULTS = "account_vaults"
        private const val VAULT_ROW = "user_id,data,revision"

        /** The read of [account]'s row. */
        fun readVault(account: AccountVector) = "GET /rest/v1/$VAULTS?select=$VAULT_ROW&user_id=eq.${account.userId}"

        /** For [script]: a setup, or a change to the key records. */
        const val WRITE_VAULT = "a write to account_vaults"
        const val LOGOUT = "POST /auth/v1/logout?scope=global"
        const val EMAIL = "a@example.test"
        const val EMAILED_CODE = "123456"
        const val CONFIRM = "POST /functions/v1/confirm-sensitive-action"
        const val REQUEST_DELETION = "POST /rest/v1/rpc/request_account_deletion"
        const val CANCEL_DELETION = "POST /rest/v1/rpc/cancel_account_deletion"

        /** With the user's id after it. */
        const val DELETION_STATUS = "GET /rest/v1/account_deletion_requests?select=*&user_id=eq."
        private val DELETION = setOf(CONFIRM, REQUEST_DELETION, CANCEL_DELETION)
        private val TABLES = setOf("notes", "tags", "note_tags", "schema_version", "note_shares", VAULTS)
        private val READ_ONLY = setOf(SIGN_IN, EXCHANGE, REFRESH, GET_USER, LOGOUT)
    }
}

class MemoryStorage(@Volatile var text: String? = null) : SessionStorage {
    override fun load() = text?.let(Unsealed::Text) ?: Unsealed.Nothing
    override fun save(text: String) {
        this.text = text
    }
    override fun delete() {
        text = null
    }
}

/**
 * Waits for what the session does on the side, such as the question about the marker after an unlock.
 * A test that compares requests needs this before it looks.
 */
suspend fun CoroutineScope.settled() = coroutineContext.job.children.toList().joinAll()

private val unlock = PassphraseUnlock(vaultDerivation)

/** The app's own session over [gateway], with the real unlock. */
fun CoroutineScope.appSession(
    gateway: SupabaseAuthGateway,
    now: () -> Duration = { 0.seconds },
    oauthRequest: OAuthRequestStore = MemoryOAuthRequestStore(),
    accountData: () -> AccountData? = { null },
    keyRecords: KeyRecordStorage? = null,
    biometrics: BiometricStore? = null,
) = AppSession(
    gateway, this, unlock::unlock, now, { vaultDerivation },
    oauthRequest = oauthRequest, biometrics = biometrics, keyRecords = keyRecords, accountData = accountData,
)
