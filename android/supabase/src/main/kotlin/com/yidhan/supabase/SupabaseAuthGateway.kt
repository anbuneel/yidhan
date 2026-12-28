package com.yidhan.supabase

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.export.AccountExportReader
import com.yidhan.core.letters.LetterServer
import com.yidhan.core.library.NotePuller
import com.yidhan.core.session.AccountDeletionGateway
import com.yidhan.core.session.AuthGateway
import com.yidhan.core.session.AuthGatewayException
import com.yidhan.core.session.OAuthRequest
import com.yidhan.core.session.SignedInUser
import com.yidhan.core.store.EditingPermission
import com.yidhan.core.store.TestAccountSetting
import com.yidhan.core.sync.LiveServer
import com.yidhan.core.sync.NoteWriteServer
import com.yidhan.core.sync.PullServer
import com.yidhan.core.sync.SchemaVersionReader
import com.yidhan.core.vault.AccountMetadataReader
import com.yidhan.core.vault.AccountMetadataStore
import com.yidhan.core.vault.MovedMarker
import com.yidhan.core.vault.VaultProcedureException
import io.ktor.client.engine.HttpClientEngine
import io.ktor.client.engine.okhttp.OkHttp
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext

/**
 * [AuthGateway] over the Supabase auth server: email, Google and GitHub sign-in, sign-out, session
 * restore and a fresh read of the account's key records. [metadataStore] and [accountSetupStore] are
 * the only ways to write them, [deletion] asks for its deletion, [noteWriteServer]
 * writes the notes, [liveServer] hears of their changes, and [letterServer] shares them.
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
    private val sockets = KtorLiveConnector(engine, KtorLiveConnector.address(configuration))

    override var beforeRequests: suspend () -> Unit by sessions::beforeRequests

    override val metadataReader: AccountMetadataReader get() = vaults
    private val vaults = SupabaseMetadataReader(api, sessions)

    override val deletion: AccountDeletionGateway = SupabaseAccountDeletion(api, sessions)

    /** Reads the notes with the same session. */
    val notePuller: NotePuller = SupabaseNotePuller(TableReader(api, sessions))

    /** Reads what a full backup needs, with the same session. */
    val accountExportReader: AccountExportReader = SupabaseAccountExportReader(api, sessions, TableReader(api, sessions))

    /** Reads the database's migration level with the same session. The answer goes to the app's `SchemaGate`. */
    val schemaVersionReader: SchemaVersionReader = SupabaseSchemaVersionReader(api, sessions)
    override val clientVersionReader: com.yidhan.core.sync.ClientVersionReader = SupabaseClientVersionReader(api, sessions)

    /**
     * Writes [userId]'s notes and tags with the same session. Null when this build does not let
     * that user edit.
     */
    fun noteWriteServer(userId: LowercaseUuid, testAccount: TestAccountSetting): NoteWriteServer? =
        if (EditingPermission.allowsEditing(userId, testAccount)) SupabaseNoteWriteServer(api, SyncRequests(sessions, userId)) else null

    /** Reads what changed in [userId]'s notes and tags, for the store. Null as for [noteWriteServer]. */
    fun pullServer(userId: LowercaseUuid, testAccount: TestAccountSetting): PullServer? =
        if (EditingPermission.allowsEditing(userId, testAccount)) SupabasePullServer(api, SyncRequests(sessions, userId)) else null

    /** [userId]'s changes as they happen, for the store. Null as for [noteWriteServer]. */
    fun liveServer(userId: LowercaseUuid, testAccount: TestAccountSetting): LiveServer? =
        if (EditingPermission.allowsEditing(userId, testAccount)) SupabaseLiveServer(sockets, SyncRequests(sessions, userId)) else null

    /** Reads and writes [userId]'s letters. Null as for [noteWriteServer]: a letter is a write too. */
    fun letterServer(userId: LowercaseUuid, testAccount: TestAccountSetting): LetterServer? =
        if (EditingPermission.allowsEditing(userId, testAccount)) SupabaseLetterServer(api, SyncRequests(sessions, userId)) else null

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

    override suspend fun markMetadataMoved(userId: LowercaseUuid) {
        try {
            sessions.beforeRequests()
            val token = sessions.live(userId).accessToken
            currentCoroutineContext().ensureActive()
            // An app from before the table may have written a key since. That one is never written over.
            val user = api.user(token).account()
            currentCoroutineContext().ensureActive()
            // The token that was asked about: it decides whose metadata this writes.
            if (user.userId == userId && !MovedMarker.saysSetUp(user.metadata)) api.updateMetadata(token, MovedMarker.fields)
        } catch (_: AuthGatewayException) {
        } catch (_: VaultProcedureException) {
        }
    }

    override fun metadataStore(userId: LowercaseUuid, mayWrite: suspend () -> Boolean): AccountMetadataStore =
        SupabaseMetadataStore(api, sessions, vaults, userId, SupabaseMetadataStore.Purpose.VAULT, mayWrite)

    override fun accountSetupStore(userId: LowercaseUuid, mayWrite: suspend () -> Boolean): AccountMetadataStore =
        SupabaseMetadataStore(api, sessions, vaults, userId, SupabaseMetadataStore.Purpose.SETUP, mayWrite)
}
