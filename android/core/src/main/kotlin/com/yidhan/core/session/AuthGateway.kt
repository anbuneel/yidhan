package com.yidhan.core.session

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.sync.ClientVersionRead
import com.yidhan.core.sync.ClientVersionReader
import com.yidhan.core.vault.AccountMetadataReader
import com.yidhan.core.vault.AccountMetadataStore

/** The signed-in account, as far as the session needs it. */
data class SignedInUser(val id: LowercaseUuid)

/**
 * Why an auth call failed. [serverMessage] is the server's own text. It is there only so
 * [SignInErrorText] can map it to the web's wording: it is never shown or logged as is, and
 * is not in the exception's message.
 */
class AuthGatewayException(val reason: Reason, val serverMessage: String = "") : Exception(reason.name) {
    enum class Reason {
        /**
         * The server refused the session: a refresh token it no longer accepts, or a read
         * refused even after a fresh refresh. That session is already cleared. A rate limit or
         * a timeout is never this.
         */
        SESSION_REJECTED,

        /** No connection, a timeout, or a response that never arrived. */
        NETWORK,

        /** The server answered with an error. */
        SERVER,

        /** A sign-in is stored on this phone, and the Keystore could not open it now. It is not lost. Nothing was sent. */
        SIGN_IN_NOT_READABLE,

        /**
         * The server answered, and the account has no row in `account_vaults`, but its `user_metadata`
         * says that it has a key. It is not a new account: never offer setup, and never use the copy
         * on this phone in place of this answer.
         */
        KEY_NOT_IN_TABLE,
    }
}

/**
 * What [AppSession] needs from the auth backend. [metadataStore] and
 * [accountSetupStore] are the only ways to write the account's key records. The `supabase` module implements it; tests use a fake.
 */
interface AuthGateway {
    /**
     * Runs before every request to the server, but for the sign-in, its refresh, the sign-out,
     * [metadataReader] and the stores. What it throws is the request's error, and nothing is sent. From any thread.
     * [AppSession] sets it: after an unlock without a connection the server is first asked whether
     * the passphrase is still the one.
     */
    var beforeRequests: suspend () -> Unit

    /** Reads the signed-in account fresh from the server on every call. */
    val metadataReader: AccountMetadataReader

    /**
     * The stored session's user, or null when none is stored.
     *
     * Refreshes the session when it has expired. A refresh the server refuses clears the
     * session and throws [AuthGatewayException.Reason.SESSION_REJECTED]. Passing trouble (no
     * connection, a timeout, a rate limit, a server error) keeps the session and returns its
     * user, so the app can show the unlock screen; unlocking reads the server anyway. A stored
     * session that cannot be opened now throws [AuthGatewayException.Reason.SIGN_IN_NOT_READABLE].
     */
    suspend fun restoreSession(): SignedInUser?

    /**
     * A store for one run of a vault procedure (the migration, the key-check upgrade, the
     * re-wrap, a recovery key), for [userId] only. It asks [mayWrite] immediately before it sends the
     * write, and sends nothing if the answer is no.
     */
    fun metadataStore(userId: LowercaseUuid, mayWrite: suspend () -> Boolean): AccountMetadataStore

    /**
     * The same, for one new-account setup. The only store that may write `encryption_salt` and
     * `encryption_version`, and only as the account's first row.
     */
    fun accountSetupStore(userId: LowercaseUuid, mayWrite: suspend () -> Boolean): AccountMetadataStore

    /**
     * Leaves [com.yidhan.core.vault.MovedMarker] in [userId]'s `user_metadata`, if it holds no key field.
     * An app from before the table then never takes the account for a new one and makes a second key.
     *
     * Call it only once the account's row is stored: the database refuses to set up an account that has
     * a salt there. Never throws, except when cancelled, and then sends nothing more: [AppSession]
     * cancels it at a sign-out. The next passphrase unlock calls it again.
     */
    suspend fun markMetadataMoved(userId: LowercaseUuid)

    /** The deletion request, its proof and its cancel. */
    val deletion: AccountDeletionGateway

    /** Email and password sign-in (`signInWithPassword` on the web). */
    suspend fun signIn(email: String, password: String): SignedInUser

    /** Where the browser starts the sign-in [request] is for. Sends nothing. */
    fun authorizeUrl(request: OAuthRequest): String

    /** Swaps a callback's [code] for a session, with the verifier of the sign-in it belongs to. */
    suspend fun signIn(code: String, request: OAuthRequest): SignedInUser

    /**
     * Clears the stored session, then asks the server to end every session of the account, as
     * the web does. Never throws: a failed request still leaves this device signed out.
     */
    suspend fun signOut()

    /** Reads `schema_version.min_android_version` in a separate fail-open request. */
    val clientVersionReader: ClientVersionReader
        get() = ClientVersionReader { ClientVersionRead.Nothing }
}
