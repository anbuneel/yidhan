package com.yidhan.supabase

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.session.AuthGatewayException
import com.yidhan.core.session.OAuthCallback
import com.yidhan.core.session.OAuthRequest
import com.yidhan.core.vault.AccountMetadata
import io.ktor.client.HttpClient
import io.ktor.client.engine.HttpClientEngine
import io.ktor.client.plugins.HttpTimeout
import io.ktor.client.plugins.HttpTimeoutConfig
import io.ktor.client.plugins.timeout
import io.ktor.client.request.HttpRequestBuilder
import io.ktor.client.request.header
import io.ktor.client.request.request
import io.ktor.client.request.setBody
import io.ktor.client.statement.bodyAsText
import io.ktor.http.ContentType
import io.ktor.http.HttpHeaders
import io.ktor.http.HttpMethod
import io.ktor.http.URLBuilder
import io.ktor.http.content.TextContent
import java.io.IOException
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.longOrNull

internal fun serverError(message: String = "") = AuthGatewayException(AuthGatewayException.Reason.SERVER, message)
internal fun sessionRejected() = AuthGatewayException(AuthGatewayException.Reason.SESSION_REJECTED)

internal val JsonElement?.text: String? get() = (this as? JsonPrimitive)?.takeIf { it.isString }?.content

internal fun parseObject(text: String): JsonObject? = try {
    Json.parseToJsonElement(text) as? JsonObject
} catch (_: SerializationException) {
    null
}

/** An answer from the auth server. Its text is never logged or shown. */
internal class AuthReply(val status: Int, private val body: String) {
    val isSuccess get() = status in 200..299

    /** 401 or 403: the server refused the access token. */
    val isRefused get() = status == 401 || status == 403

    private val json by lazy { parseObject(body) }

    /** Error replies since API version 2024-01-01 are `{"code": "<error code>", "message": "..."}`. */
    val errorCode get() = json?.get("code").text ?: json?.get("error_code").text
    val errorMessage get() = json?.get("message").text ?: json?.get("msg").text.orEmpty()

    /** The rows in a table reply. */
    fun rows(): List<JsonObject> = (parsed() as? JsonArray)?.map { it as? JsonObject ?: throw serverError() } ?: throw serverError()

    /** What a database function that returns one row sent. Nothing is `null` or a row of nulls. */
    fun returnedRow(): JsonObject? = when (val row = parsed()) {
        JsonNull -> null
        is JsonObject -> row.takeUnless { it.values.all { value -> value is JsonNull } }
        else -> throw serverError()
    }

    private fun parsed(): JsonElement {
        if (!isSuccess) throw serverError()
        return try {
            Json.parseToJsonElement(body)
        } catch (_: SerializationException) {
            throw serverError()
        }
    }

    /** A field of an object reply. */
    operator fun get(field: String): JsonElement? = json?.get(field)

    /** The session in a token reply. [userId] stands in when the reply names no user. */
    fun session(nowSeconds: Long, userId: LowercaseUuid? = null): AuthSession {
        val user = (json?.get("user") as? JsonObject)?.get("id").text?.let(LowercaseUuid::parse) ?: userId
        val access = json?.get("access_token").text
        val refresh = json?.get("refresh_token").text
        val lifetime = (json?.get("expires_in") as? JsonPrimitive)?.longOrNull
        if (user == null || access.isNullOrEmpty() || refresh.isNullOrEmpty() || lifetime == null) throw serverError()
        return AuthSession(access, refresh, nowSeconds + lifetime, user)
    }

    /** The account in a user reply. The metadata stays raw JSON, every field and number as stored. */
    fun account(): AccountMetadata {
        if (!isSuccess) throw serverError()
        val user = json ?: throw serverError()
        val id = user["id"].text?.let(LowercaseUuid::parse) ?: throw serverError()
        val metadata = when (val stored = user["user_metadata"]) {
            null, JsonNull -> JsonObject(emptyMap())
            is JsonObject -> stored
            else -> throw serverError()
        }
        return AccountMetadata(id, metadata)
    }
}

/**
 * The auth server's requests, one function each, and the tables' ([SupabaseNotePuller] and
 * [SupabaseNoteWriteServer] build those). Every one sends what supabase-js sends. No
 * request is sent twice here, and none is logged.
 *
 * Not `supabase-kt`'s auth plugin: see `DECISIONS.md`, 2026-12-26.
 */
internal class AuthApi(private val configuration: SupabaseConfiguration, engine: HttpClientEngine) {
    private val client = HttpClient(engine) {
        // A redirect would send the token somewhere else.
        followRedirects = false
        install(HttpTimeout) {
            requestTimeoutMillis = 30_000
            connectTimeoutMillis = 15_000
        }
    }

    suspend fun signIn(email: String, password: String): AuthReply =
        send(HttpMethod.Post, "token?grant_type=password", body = jsonOf("email" to email, "password" to password))

    /** The page the browser opens to sign in with a provider. The app itself never requests it. */
    fun authorizeUrl(request: OAuthRequest): String = URLBuilder("https://${configuration.host}/auth/v1/authorize").apply {
        parameters.append("provider", request.provider.id)
        parameters.append("redirect_to", OAuthCallback.URL)
        parameters.append("code_challenge", request.challenge)
        parameters.append("code_challenge_method", "s256")
    }.buildString()

    suspend fun exchange(code: String, request: OAuthRequest): AuthReply =
        send(HttpMethod.Post, "token?grant_type=pkce", body = jsonOf("auth_code" to code, "code_verifier" to request.verifier))

    suspend fun refresh(refreshToken: String): AuthReply =
        send(HttpMethod.Post, "token?grant_type=refresh_token", body = jsonOf("refresh_token" to refreshToken))

    /** Ends every session of the account, as the web's `signOut()` does by default. */
    suspend fun signOut(accessToken: String): AuthReply = send(HttpMethod.Post, "logout?scope=global", accessToken)

    suspend fun user(accessToken: String): AuthReply = send(HttpMethod.Get, "user", accessToken)

    /** `supabase.auth.updateUser({ data })`. Only for the marker: no key record is written here. */
    suspend fun updateMetadata(accessToken: String, patch: JsonObject): AuthReply =
        send(HttpMethod.Put, "user", accessToken, JsonObject(mapOf("data" to patch)))

    /** One of the project's Edge Functions. */
    suspend fun function(accessToken: String, name: String, vararg fields: Pair<String, String>): AuthReply =
        send(HttpMethod.Post, name, accessToken, jsonOf(*fields), service = "functions/v1")

    /** One of the database's functions, through PostgREST. */
    suspend fun rpc(accessToken: String, name: String, vararg fields: Pair<String, String>): AuthReply =
        send(HttpMethod.Post, "rpc/$name", accessToken, jsonOf(*fields), service = "rest/v1")

    /** A `GET` of one table through PostgREST. [query] is the path and parameters, already encoded. */
    suspend fun table(accessToken: String, query: String): AuthReply =
        send(HttpMethod.Get, query, accessToken, service = "rest/v1") { untilSilence() }

    /** A write to one table through PostgREST. The answer holds the rows it wrote when [query] has a `select`. */
    suspend fun write(accessToken: String, method: HttpMethod, query: String, body: JsonObject? = null): AuthReply =
        send(method, query, accessToken, body, service = "rest/v1") {
            header("Prefer", if ("select=" in query) "return=representation" else "return=minimal")
            untilSilence()
        }

    /** A page or a note can be megabytes: only silence ends the request, not the time it takes. */
    private fun HttpRequestBuilder.untilSilence() = timeout {
        requestTimeoutMillis = HttpTimeoutConfig.INFINITE_TIMEOUT_MS
        socketTimeoutMillis = 30_000
    }

    private fun jsonOf(vararg fields: Pair<String, String>) = JsonObject(fields.associate { (name, value) -> name to JsonPrimitive(value) })

    private suspend fun send(
        method: HttpMethod,
        path: String,
        accessToken: String? = null,
        body: JsonObject? = null,
        service: String = "auth/v1",
        configure: HttpRequestBuilder.() -> Unit = {},
    ): AuthReply = try {
        val response = client.request("https://${configuration.host}/$service/$path") {
            configure()
            this.method = method
            header("apikey", configuration.anonKey)
            header(HttpHeaders.Authorization, "Bearer ${accessToken ?: configuration.anonKey}")
            header("X-Supabase-Api-Version", "2024-01-01")
            if (body != null) setBody(TextContent(body.toString(), ContentType.Application.Json))
        }
        AuthReply(response.status.value, response.bodyAsText())
    } catch (_: IOException) {
        // Timeouts are IOExceptions too. The cause can name the address, so it is not kept.
        throw AuthGatewayException(AuthGatewayException.Reason.NETWORK)
    }
}
