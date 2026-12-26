package com.yidhan.supabase

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.session.AuthGateway
import com.yidhan.core.session.AuthGatewayException
import com.yidhan.core.session.OAuthRequest
import com.yidhan.core.session.SignedInUser
import com.yidhan.core.vault.AccountMetadata
import com.yidhan.core.vault.AccountMetadataReader
import com.yidhan.core.vault.AccountMetadataStore
import io.ktor.client.engine.HttpClientEngine
import io.ktor.client.engine.okhttp.OkHttp
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext

/**
 * [AuthGateway] over the Supabase auth server: email, Google and GitHub sign-in, sign-out, session
 * restore and a fresh read of the account. [metadataStore] and [accountSetupStore] are the
 * only ways to write; [AuthGateway] does not have them.
 */
class SupabaseAuthGateway internal constructor(
    configuration: SupabaseConfiguration,
    storage: SessionStorage,
    /** Tests record the requests here. */
    engine: HttpClientEngine,
    /** The time in seconds since 1970. */
    nowSeconds: () -> Long,
) : AuthGateway {
    constructor(configuration: SupabaseConfiguration, storage: SessionStorage) :
        this(configuration, storage, OkHttp.create(), { System.currentTimeMillis() / 1000 })

    private val api = AuthApi(configuration, engine)
    private val sessions = AuthSessions(api, storage, nowSeconds)
    private val clock = nowSeconds

    override val metadataReader: AccountMetadataReader = SupabaseMetadataReader(api, sessions)

    override suspend fun restoreSession(): SignedInUser? {
        val stored = sessions.current() ?: return null
        return try {
            SignedInUser(sessions.live().userId)
        } catch (error: AuthGatewayException) {
            if (error.reason == AuthGatewayException.Reason.SESSION_REJECTED) throw error
            // Offline, rate-limited or a server error: the session stays.
            SignedInUser(stored.userId)
        }
    }

    override suspend fun signIn(email: String, password: String) = signedIn(api.signIn(email, password))

    override fun authorizeUrl(request: OAuthRequest) = api.authorizeUrl(request)

    override suspend fun signIn(code: String, request: OAuthRequest) = signedIn(api.exchange(code, request))

    private suspend fun signedIn(reply: AuthReply): SignedInUser {
        if (!reply.isSuccess) throw serverError(reply.errorMessage)
        val session = reply.session(clock())
        sessions.signedIn(session)
        return SignedInUser(session.userId)
    }

    override suspend fun signOut() = withContext(NonCancellable) {
        val ended = sessions.clear() ?: return@withContext
        try {
            // The server refuses a logout with a token that has run out, and the refresh token
            // would live on. The web refreshes first too.
            val token = if (sessions.isExpiring(ended)) {
                api.refresh(ended.refreshToken).session(clock(), ended.userId).accessToken
            } else {
                ended.accessToken
            }
            api.signOut(token)
        } catch (_: AuthGatewayException) {
            // This device is signed out either way.
        }
    }

    /**
     * A store for one run of a vault procedure (the migration, the key-check upgrade, the
     * re-wrap), for [userId] only. It asks [mayWrite] immediately before it sends the write,
     * and sends nothing if the answer is no.
     */
    fun metadataStore(userId: LowercaseUuid, mayWrite: suspend () -> Boolean): AccountMetadataStore =
        SupabaseMetadataStore(api, sessions, metadataReader, userId, SupabaseMetadataStore.Purpose.VAULT, mayWrite)

    /**
     * A store for one new-account setup. It may also write `encryption_salt` and
     * `encryption_version`, which no other store writes.
     */
    fun accountSetupStore(userId: LowercaseUuid, mayWrite: suspend () -> Boolean): AccountMetadataStore =
        SupabaseMetadataStore(api, sessions, metadataReader, userId, SupabaseMetadataStore.Purpose.SETUP, mayWrite)
}

/** A fresh `GET /auth/v1/user` on every call, as `supabase.auth.getUser()` on the web. */
internal class SupabaseMetadataReader(private val api: AuthApi, private val sessions: AuthSessions) : AccountMetadataReader {
    override suspend fun readAccount(): AccountMetadata {
        val session = sessions.live()
        val first = api.user(session.accessToken)
        if (!first.isRefused) return first.account()

        // The server refused a token this phone thought was good: a clock that runs slow, or a
        // token that ran out on the way. Refresh once and try again.
        val renewed = sessions.refresh(session)
        val second = api.user(renewed.accessToken)
        if (!second.isRefused) return second.account()

        // A token made a moment ago is refused too: the user is gone or banned.
        sessions.end(renewed)
        throw sessionRejected()
    }
}
