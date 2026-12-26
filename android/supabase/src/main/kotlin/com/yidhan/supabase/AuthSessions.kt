package com.yidhan.supabase

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.session.AuthGatewayException
import com.yidhan.core.vault.VaultProcedureException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.longOrNull

/** The sign-in: two tokens, when the first runs out, and whose they are. Not the vault. */
internal class AuthSession(val accessToken: String, val refreshToken: String, val expiresAt: Long, val userId: LowercaseUuid) {
    override fun toString() = "AuthSession"

    fun toStored(): String = JsonObject(
        mapOf(
            "access_token" to JsonPrimitive(accessToken),
            "refresh_token" to JsonPrimitive(refreshToken),
            "expires_at" to JsonPrimitive(expiresAt),
            "user_id" to JsonPrimitive(userId.value),
        ),
    ).toString()

    companion object {
        fun fromStored(text: String): AuthSession? {
            val json = parseObject(text) ?: return null
            return AuthSession(
                accessToken = json["access_token"].text ?: return null,
                refreshToken = json["refresh_token"].text ?: return null,
                expiresAt = (json["expires_at"] as? JsonPrimitive)?.longOrNull ?: return null,
                userId = json["user_id"].text?.let(LowercaseUuid::parse) ?: return null,
            )
        }
    }
}

/**
 * The one signed-in session, in memory and in [storage], and its refresh.
 *
 * A session ends in three ways: a sign-out, a refresh the server refuses outright, or a token
 * it refuses right after a refresh. A rate limit, a timeout or a server error never ends one.
 * A change made for one session never touches the session that has replaced it.
 */
internal class AuthSessions(
    private val api: AuthApi,
    private val storage: SessionStorage,
    private val nowSeconds: () -> Long,
) {
    /** Guards [session] and [storage]. Never held during a request, so a sign-out never waits for one. */
    private val state = Mutex()
    private var session: AuthSession? = null
    private var isLoaded = false

    /** [com.yidhan.core.session.AuthGateway.beforeRequests]. */
    @Volatile
    var beforeRequests: suspend () -> Unit = {}

    /** One refresh at a time: the server accepts a refresh token once. */
    private val refreshing = Mutex()

    private suspend fun <R> withState(body: () -> R): R = withContext(NonCancellable + Dispatchers.IO) {
        state.withLock {
            if (!isLoaded) {
                val stored = storage.load()
                session = (stored as? Unsealed.Text)?.let { AuthSession.fromStored(it.value) }
                // The next use tries again.
                isLoaded = stored != Unsealed.NotNow
            }
            body()
        }
    }

    private fun set(next: AuthSession?) {
        session = next
        isLoaded = true
        if (next == null) storage.delete() else storage.save(next.toStored())
    }

    /** Null when nobody is signed in. Throws when a sign-in is stored and cannot be opened now. */
    suspend fun current(): AuthSession? = withState {
        if (!isLoaded) throw AuthGatewayException(AuthGatewayException.Reason.SIGN_IN_NOT_READABLE)
        session
    }

    suspend fun signedIn(next: AuthSession) = withState { set(next) }

    /** Signs this device out. Returns the session that was stored, for the server's logout. */
    suspend fun clear(): AuthSession? = withState { session.also { set(null) } }

    /** Puts [next] in place of [old]. False when [old] is no longer the session. */
    private suspend fun replace(old: AuthSession, next: AuthSession?): Boolean = withState {
        (session?.accessToken == old.accessToken).also { isCurrent -> if (isCurrent) set(next) }
    }

    /** Ends [refused], if it is still the session. */
    suspend fun end(refused: AuthSession) {
        replace(refused, null)
    }

    fun isExpiring(session: AuthSession) = session.expiresAt - nowSeconds() < EXPIRY_MARGIN_SECONDS

    /** The session, refreshed first when its access token has run out or is about to. */
    suspend fun live(/** Whose session it must be. Null for whoever is signed in. */ userId: LowercaseUuid? = null): AuthSession {
        val stored = current() ?: throw sessionRejected()
        val live = if (isExpiring(stored)) refresh(stored) else stored
        if (userId != null && live.userId != userId) throw accountChanged()
        return live
    }

    /** Swaps [stale] for a new session. Finishes even if the caller is cancelled, or the new token would be lost. */
    suspend fun refresh(stale: AuthSession): AuthSession = withContext(NonCancellable) {
        refreshing.withLock {
            val current = current() ?: throw sessionRejected()
            if (current.userId != stale.userId) throw accountChanged()
            // Another caller refreshed it while this one waited.
            if (current.accessToken != stale.accessToken) return@withLock current
            val reply = api.refresh(stale.refreshToken)
            if (!reply.isSuccess) {
                if (reply.errorCode !in SESSION_IS_OVER) throw serverError(reply.errorMessage)
                end(stale)
                throw sessionRejected()
            }
            val next = reply.session(nowSeconds(), stale.userId)
            // Signed out, or someone else signed in, while it ran: the new tokens are dropped.
            if (!replace(stale, next)) throw accountChanged()
            next
        }
    }

    /**
     * Sends [request] with the session's token. If the server refuses the token, refreshes once
     * and sends it again: the phone's clock may run slow, or the token ran out on the way. A
     * token made a moment ago and refused too ends the session: the user is gone or banned.
     */
    suspend fun send(
        userId: LowercaseUuid? = null,
        isRefused: (AuthReply) -> Boolean = AuthReply::isRefused,
        request: suspend (accessToken: String) -> AuthReply,
    ): AuthReply {
        beforeRequests()
        return sendAtOnce(userId, isRefused, request)
    }

    /** As [send], and nothing runs before it. Only for the read of the account, which [beforeRequests] itself may need. */
    suspend fun sendAtOnce(
        userId: LowercaseUuid? = null,
        isRefused: (AuthReply) -> Boolean = AuthReply::isRefused,
        request: suspend (accessToken: String) -> AuthReply,
    ): AuthReply {
        val session = live(userId)
        val first = request(session.accessToken)
        if (!isRefused(first)) return first
        val renewed = refresh(session)
        val second = request(renewed.accessToken)
        if (!isRefused(second)) return second
        end(renewed)
        throw sessionRejected()
    }

    private fun accountChanged() = VaultProcedureException(VaultProcedureException.Reason.ACCOUNT_CHANGED)

    private companion object {
        /** As supabase-swift: a token this close to its end counts as run out. */
        const val EXPIRY_MARGIN_SECONDS = 30

        /** The server's codes for a refresh token it will never accept. Anything else is passing trouble. */
        val SESSION_IS_OVER = setOf(
            "session_not_found",
            "session_expired",
            "refresh_token_not_found",
            "refresh_token_already_used",
            "user_banned",
        )
    }
}
