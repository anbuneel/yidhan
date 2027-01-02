package com.yidhan.core.session

import com.yidhan.core.biometric.BiometricAvailability
import com.yidhan.core.biometric.BiometricCopy
import com.yidhan.core.biometric.BiometricItemInfo
import com.yidhan.core.biometric.BiometricKind
import com.yidhan.core.biometric.BiometricRead
import com.yidhan.core.biometric.BiometricStop
import com.yidhan.core.biometric.BiometricStore
import com.yidhan.core.crypto.KeyDerivation
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.MasterKey
import com.yidhan.core.sync.ClientVersionGate
import com.yidhan.core.sync.ClientVersionGuard
import com.yidhan.core.sync.ClientVersionStatus
import com.yidhan.core.vault.AccountMetadata
import com.yidhan.core.vault.AccountMetadataReader
import com.yidhan.core.vault.KeyRecordStorage
import com.yidhan.core.vault.KeyRecords
import com.yidhan.core.vault.LegacyKeyCheckUpgrade
import com.yidhan.core.vault.PassphrasePolicy
import com.yidhan.core.vault.PassphraseUnlock
import com.yidhan.core.vault.PassphraseUnlockException
import com.yidhan.core.vault.PendingRecovery
import com.yidhan.core.vault.RecoveryKey
import com.yidhan.core.vault.RecoveryKit
import com.yidhan.core.vault.RecoveryUnlock
import com.yidhan.core.vault.VaultMigration
import com.yidhan.core.vault.VaultProcedureException
import com.yidhan.core.vault.isTruthy
import com.yidhan.core.vault.readAccountOf
import java.nio.CharBuffer
import kotlin.math.ceil
import kotlin.time.Duration
import kotlin.time.Duration.Companion.hours
import kotlin.time.Duration.Companion.seconds
import kotlin.time.DurationUnit
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject

/** What the unlock form shows under the field. */
sealed interface UnlockNotice {
    data class Message(val text: String) : UnlockNotice

    /** Five wrong passphrases in a row. The text counts down: [AppSession.lockoutSecondsRemaining]. */
    data object LockedOut : UnlockNotice
}

/** The fingerprint button on the unlock screen. */
data class BiometricOffer(
    val kind: BiometricKind,
    /** The prompt opens by itself, once, when the app is in front. */
    val startsItself: Boolean,
)

/** Fingerprint unlock in the open app. */
data class BiometricSetting(
    val kind: BiometricKind,
    val isOn: Boolean,
    /** "Use your fingerprint next time?" is on screen. */
    val isAsking: Boolean = false,
    val isWorking: Boolean = false,
    /** Why turning it on failed. */
    val note: String? = null,
)

data class SessionState(
    val screen: Screen,
    val user: SignedInUser? = null,
    val signInError: String? = null,
    val unlockNotice: UnlockNotice? = null,
    /** A sign-in, an unlock or the save of a new passphrase is running. */
    val isWorking: Boolean = false,
    /** The provider whose browser sign-in is running. [isWorking] is true with it. */
    val oauthProvider: OAuthProvider? = null,
    /** The unlock screen shows the recovery-key form in place of the passphrase form. */
    val usesRecoveryKey: Boolean = false,
    /**
     * The account holds a recovery wrap, as of the last answered read. Only for
     * the wording: the recovery-key form is always offered, as on the web.
     */
    val hasRecoveryKey: Boolean = false,
    /** What the last answered read of the account says about it. */
    val recoveryKeyState: RecoveryKeyState = RecoveryKeyState.UNKNOWN,
    val newPassphraseError: String? = null,
    /** On the unlock screen. Null when no fingerprint opens this account here. */
    val biometricOffer: BiometricOffer? = null,
    /** In the open app. Null when the phone cannot do it. */
    val biometricSetting: BiometricSetting? = null,
    /** "Sign out of this phone?" is on screen, with what that would lose. */
    val signOutQuestion: UnsentWork? = null,
) {
    enum class Screen {
        /** No project host or key in this build. No network call is made. */
        NOT_CONFIGURED,

        /** Restoring a stored session at launch. */
        STARTING,
        SIGN_IN,

        /** The server has answered that the account has no key anywhere. [AppSession.setup] has the step. */
        SET_UP,
        LOCKED,

        /**
         * A recovery key opened the vault. The keys are held back, and [AppSession.keyHolder]
         * is empty, until a new passphrase is saved.
         */
        NEW_PASSPHRASE,
        UNLOCKED,
    }
}

/** The unlock procedure. Tests wrap the real one to see the keys it returns. */
fun interface Unlocker {
    suspend fun unlock(passphrase: CharArray, reader: AccountMetadataReader): PassphraseUnlock.Outcome
}

/**
 * The app's sign-in and vault state (`AppSession.swift`): sign in, unlock with a passphrase or
 * a recovery key, lock, auto-lock, sign out.
 *
 * It writes the account's key records in four places: the follow-ups of a passphrase unlock (the
 * key-check upgrade and the migration), the new passphrase after a recovery-key unlock, the setup
 * of a new account ([setup]), and a recovery key made in the open app ([recoveryKit]). After a setup and a passphrase unlock it also leaves a marker for older
 * apps, which holds no key ([AuthGateway.markMetadataMoved]). [deletion] asks for the account's deletion or cancels it. An account
 * with a vault and a current key check is never written to by a passphrase unlock.
 *
 * Without a connection it unlocks from a copy of the account's key records on this phone
 * ([KeyRecords]). Before the next request goes out, the server is asked whether they still hold.
 *
 * Every change of user or vault state moves [epoch], and every move wipes the held keys, the
 * follow-up tickets and the keys of an unfinished recovery. A sign-in or unlock started under an
 * older epoch drops its result when it finishes, so an unlock still running when the reader
 * locks or signs out hands its keys to nobody. A write asks for its epoch right before it is
 * sent, so none goes out after a lock.
 *
 * Not thread-safe: [scope] must run on one thread, the main thread in the app, and every
 * function is called there. The scope must outlive any screen, or turning the phone would
 * cancel an unlock.
 */
class AppSession(
    /** Null when the build has no configuration. The session then does nothing. */
    server: AuthGateway?,
    private val scope: CoroutineScope,
    private val unlocker: Unlocker,
    /** A clock that only moves forward, and keeps counting while the phone sleeps. */
    private val now: () -> Duration,
    /** Argon2id for the recovery key and the migration. Loading it may take time. */
    private val derivation: suspend () -> KeyDerivation,
    /** The reader's choice of auto-lock time. Null: never. Read each time the app goes away or comes back. */
    private val autoLockAfter: (LowercaseUuid) -> Duration? = { DEFAULT_AUTO_LOCK },
    /** The browser sign-in the app is waiting for. Empty means every callback is ignored. */
    private val oauthRequest: OAuthRequestStore = MemoryOAuthRequestStore(),
    /** Null: no fingerprint unlock. */
    private val biometrics: BiometricStore? = null,
    /** The copy of the key records on this phone. Null: no unlock without a connection. */
    keyRecords: KeyRecordStorage? = null,
    /** The notes on this phone. Asked for at each use: it is made with this session. Null: none are kept. */
    private val accountData: () -> AccountData? = { null },
    /** Advisory minimum Android client version gate, shared with [SyncedNotes]. */
    val clientVersionGate: ClientVersionGate = ClientVersionGate(),
) {
    private val mutableCheckingClientVersion = MutableStateFlow(false)
    val isCheckingClientVersion: StateFlow<Boolean> = mutableCheckingClientVersion.asStateFlow()

    /** Reads `schema_version.min_android_version` in a separate fail-open request. Never caches `Ok`. */
    suspend fun refreshClientVersion(): ClientVersionStatus {
        val gateway = this.gateway ?: return clientVersionGate.status
        return clientVersionGate.apply(gateway.clientVersionReader.read())
    }

    /** Manual "Check again" for the setup update-required screen. */
    fun recheckClientVersion(): Job = run {
        if (mutableCheckingClientVersion.value) return@run
        mutableCheckingClientVersion.value = true
        try {
            refreshClientVersion()
        } finally {
            mutableCheckingClientVersion.value = false
        }
    }
    private val mutableState = MutableStateFlow(
        SessionState(if (server == null) SessionState.Screen.NOT_CONFIGURED else SessionState.Screen.STARTING),
    )
    val state: StateFlow<SessionState> = mutableState.asStateFlow()

    /** The open vault's keys. Tests assert on this, not on the screen. */
    val keyHolder = VaultKeyHolder()

    private val copy = KeyRecordCopy(keyRecords, scope, ::noteRecoveryKey) { state.value.user?.id }
    private val gateway: AuthGateway? = server?.let(copy::over)

    /** What the open vault was opened from without a connection, until the server has been asked about it. */
    @Volatile
    private var unconfirmed: KeyRecords? = null
    private var asking: Deferred<Exception?>? = null

    init {
        server?.beforeRequests = ::confirmUnlock
    }

    private class Lockout(val failedAttempts: Int, val until: Duration? = null)

    /** By user, so a lockout outlasts a sign-out and never falls on another account. */
    private val lockouts = mutableMapOf<LowercaseUuid, Lockout>()
    private var epoch = 0
    private var launch: Job? = null
    private var backgroundedAt: Duration? = null

    /**
     * The sign-out still running. A sign-in waits for it, so a late logout cannot end the session
     * that sign-in creates, and the notes here are gone before anyone else is in.
     */
    private var pendingSignOut: Job? = null

    /** Codes that have already come back. None is looked at twice, whatever became of it. */
    private val seenCodes = mutableSetOf<String>()
    /** The tickets of the follow-ups running now, and the run itself. */
    private var followUp: PassphraseUnlock.FollowUp? = null
    private var followUpRun: Job? = null

    /** The marker for older apps, on its way. A lock lets it go on: it holds no key. A sign-out stops it. */
    private var marking: Job? = null

    internal class Recovery(val keys: PendingRecovery) {
        /**
         * A save under this recovery reached the wire, so no later failure may say that nothing
         * changed. Kept over retries: the first may have landed unconfirmed.
         */
        var writeSent = false
    }

    /** Keys a recovery key opened, until a new passphrase is saved. */
    internal var recovery: Recovery? = null
        private set

    private val screen get() = state.value.screen

    /** Setting up a new account, while the screen is [SessionState.Screen.SET_UP]. */
    val setup: SetupFlow = SetupFlow(
        gateway, { state.value.user.takeIf { screen == SessionState.Screen.SET_UP } }, derivation, ::run,
        onOpen = { keys ->
            state.value.user?.let {
                opened(keys, it)
                accountData()?.accountSetUp()
                askAboutBiometrics(it)
            }
        },
        onSetUpElsewhere = {
            // The recovery key this setup showed is not the account's.
            setup.drop()
            showLocked(biometricsStart = false)
            showNotice(UnlockNotice.Message(SetupCopy.SET_UP_ELSEWHERE))
        },
        onSessionRefused = ::showSignIn,
        onStored = ::leaveMarker,
        clientVersionGate = clientVersionGate,
        refreshClientVersion = ::refreshClientVersion,
    )

    /** Making or replacing the recovery key, in the open app. */
    val recoveryKit = RecoveryKitFlow(::run, ::makeRecoveryKit, ::saveRecoveryKit, ::refreshRecoveryKeyState) {
        state.value.recoveryKeyState.takeIf { screen == SessionState.Screen.UNLOCKED }
    }

    /** Asking for the account's deletion, and "Welcome back". */
    val deletion = DeletionFlow(
        gateway?.deletion, { state.value.user }, ::run, ::unsentWork,
        onSignOut = { evenUnsent -> signOut(evenUnsent) }, onLeave = { requestSignOut() }, onSessionRefused = ::showSignIn,
    )

    private fun nextEpoch(): Int {
        // Set only while keys are held.
        unconfirmed = null
        keyHolder.clear()
        oauthRequest.clear()
        followUp?.wipe()
        followUp = null
        followUpRun?.cancel()
        recovery?.keys?.discard()
        recovery = null
        setup.drop()
        recoveryKit.drop()
        deletion.vaultClosed()
        // It was asked about another state of things.
        cancelSignOut()
        return ++epoch
    }

    /** Runs [body] up to its first wait before returning, so a second tap sees `isWorking`. */
    private fun run(body: suspend () -> Unit): Job = scope.launch(start = CoroutineStart.UNDISPATCHED) { body() }

    // Launch

    /** Restores a stored session. Runs once, however often it is called. */
    fun start(): Job = launch ?: run {
        if (gateway == null) return@run
        val started = nextEpoch()
        var isLost = true
        val restored = try {
            gateway.restoreSession()
        } catch (error: Exception) {
            rethrowCancellation(error)
            // The gateway has already cleared a refused session. Any other failure lands on sign-in
            // too, and the sign-in may still be there at the next launch, with what it opens.
            isLost = error.isSessionRejected
            null
        }
        if (epoch != started) return@run
        if (restored == null) showSignIn(isLost) else enterLocked(gateway, restored)
    }.also { launch = it }

    // Sign-in and sign-out

    fun signIn(email: String, password: String): Job = run {
        if (gateway == null || screen != SessionState.Screen.SIGN_IN || state.value.isWorking) return@run
        val address = email.trim()
        if (address.isEmpty() || password.isEmpty()) return@run
        val started = nextEpoch()
        mutableState.update { it.copy(signInError = null, isWorking = true) }
        pendingSignOut?.join()
        if (epoch == started) finishSignIn(gateway, started) { gateway.signIn(address, password) }
    }

    /**
     * Starts a Google or GitHub sign-in. [openBrowser] shows the address and returns false when
     * no browser could open. The sign-in then waits for [handleSignInCallback] or, when the
     * reader comes back without one, [returnedToApp].
     */
    fun signIn(provider: OAuthProvider, openBrowser: (url: String) -> Boolean): Job = run {
        if (gateway == null || screen != SessionState.Screen.SIGN_IN || state.value.isWorking) return@run
        val started = nextEpoch()
        mutableState.update { it.copy(signInError = null, isWorking = true, oauthProvider = provider) }
        pendingSignOut?.join()
        if (epoch != started) return@run
        val request = OAuthRequest.new(provider)
        oauthRequest.save(request)
        if (!openBrowser(gateway.authorizeUrl(request))) {
            oauthRequest.clear()
            showSignInError(SignInErrorText.GENERIC)
        }
    }

    /**
     * The app was opened with [url], which any app or web page can do. It counts only when it is
     * the exact callback and a browser sign-in is waiting, and that sign-in is used up by it.
     * Anything else is ignored: nothing is sent and nothing on screen changes. A code from
     * another sign-in fails at the server, which wants the verifier that made it.
     */
    fun handleSignInCallback(url: String): Job = run {
        val callback = OAuthCallback.parse(url)
        if (gateway == null || callback == OAuthCallback.Parsed.NotTheCallback) return@run
        if (callback is OAuthCallback.Parsed.Code && !seenCodes.add(callback.value)) return@run
        // Taken before the first wait, so `returnedToApp` does not cancel it.
        val request = oauthRequest.load() ?: return@run
        oauthRequest.clear()
        // Android can end the process behind the browser; the callback then starts the app.
        start().join()
        if (screen != SessionState.Screen.SIGN_IN) return@run
        val started = nextEpoch()
        mutableState.update { it.copy(signInError = null, isWorking = true, oauthProvider = request.provider) }
        when (callback) {
            is OAuthCallback.Parsed.Code -> finishSignIn(gateway, started) { gateway.signIn(callback.value, request) }
            else -> showSignInError(SignInErrorText.GENERIC)
        }
    }

    /**
     * The app's own screen is in front again. A browser sign-in still waiting for its callback
     * was closed by the reader: it is over, nothing is said, and a late callback is ignored.
     */
    fun returnedToApp() {
        if (oauthRequest.load() == null) return
        oauthRequest.clear()
        if (state.value.oauthProvider != null) mutableState.update { it.copy(isWorking = false, oauthProvider = null) }
    }

    private suspend fun finishSignIn(gateway: AuthGateway, started: Int, signIn: suspend () -> SignedInUser) {
        val user = try {
            signIn()
        } catch (error: Exception) {
            rethrowCancellation(error)
            if (epoch == started) showSignInError(SignInErrorText.of(error))
            return
        }
        if (epoch != started) return
        // A sign-in that could not be read at launch left what goes with it. It may be someone else's.
        if (biometrics?.hasItem(user.id) == false) biometrics.delete()
        copy.keepOnly(user.id)
        if (epoch == started) enterLocked(gateway, user)
    }

    private fun showSignInError(text: String) =
        mutableState.update { it.copy(signInError = text, isWorking = false, oauthProvider = null) }

    private suspend fun unsentWork(): UnsentWork =
        state.value.user?.let { accountData()?.unsentWork(it.id) } ?: UnsentWork.Nothing

    /**
     * The reader's own "Sign out" (`requestSignOut` on the iPhone). It deletes the notes on this
     * phone, so it asks first when some of them are not on the server.
     */
    fun requestSignOut(): Job = run {
        if (!isSignedIn) return@run
        val started = epoch
        val work = unsentWork()
        when {
            epoch != started -> Unit
            // Looks again before it deletes: the reader may have written something since.
            work == UnsentWork.Nothing -> signOut()
            else -> mutableState.update { it.copy(signOutQuestion = work) }
        }
    }

    /** "Sign out anyway". Does nothing once the question is gone: a lock or an ended session takes it away. */
    fun confirmSignOut() {
        if (state.value.signOutQuestion != null) signOut(evenUnsent = true)
    }

    fun cancelSignOut() = mutableState.update { it.copy(signOutQuestion = null) }

    /**
     * Signs out and asks nothing, so notes that are not on the server stay on this phone, for when
     * the reader comes back.
     *
     * Clears the keys and the screen first, then the notes here and the session on the server. The
     * returned job ends when the server has answered or could not be reached.
     */
    fun signOut(): Job = signOut(evenUnsent = false)

    private val isSignedIn
        get() = gateway != null && screen != SessionState.Screen.NOT_CONFIGURED && screen != SessionState.Screen.SIGN_IN

    private fun signOut(evenUnsent: Boolean): Job {
        if (gateway == null || !isSignedIn) return run {}
        val user = state.value.user
        showSignIn()
        val previous = pendingSignOut
        return run {
            previous?.join()
            coroutineScope {
                // At once: the server can take its time to answer.
                launch(start = CoroutineStart.UNDISPATCHED) { user?.let { accountData()?.delete(it.id, evenUnsent) } }
                launch { copy.settled() }
                gateway.signOut()
            }
        }.also { pendingSignOut = it }
    }

    /**
     * A read made with [keys] found that the server has ended the session. Does nothing when
     * the vault has closed since, so a late refusal cannot sign out the next user.
     */
    internal fun sessionRefused(keys: MasterKey) {
        if (keyHolder.keys === keys) showSignIn()
    }

    // Unlock and lock

    /** Unlocks with a passphrase. Takes [passphrase] over and zeroes it, whatever happens. */
    fun unlock(passphrase: CharArray): Job = run {
        try {
            unlockNow(passphrase)
        } finally {
            passphrase.fill('\u0000')
        }
    }

    private suspend fun unlockNow(passphrase: CharArray) {
        val user = state.value.user
        if (gateway == null || user == null || screen != SessionState.Screen.LOCKED || state.value.isWorking) return
        if (passphrase.isEmpty()) return showNotice(UnlockNotice.Message(UnlockCopy.EMPTY_PASSPHRASE))
        if (lockoutSecondsRemaining() != null) return showNotice(UnlockNotice.LockedOut)

        // A new epoch, so the setup check still reading from the screen's arrival cannot move
        // the screen or sign out from under this unlock.
        val started = nextEpoch()
        mutableState.update { it.copy(unlockNotice = null, isWorking = true) }
        val reader = UnlockReader(gateway, user.id)
        val outcome = try {
            unlocker.unlock(passphrase, reader)
        } catch (error: Exception) {
            rethrowCancellation(error)
            if (epoch == started) handleUnlockFailure(gateway, user, error)
            return
        }
        // Locked or signed out while it ran: nobody gets the keys, and they are wiped.
        if (epoch != started) return outcome.close()
        when (outcome) {
            is PassphraseUnlock.Unlocked -> {
                opened(outcome.keys, user, from = reader.copy)
                // Both need the server's own records.
                if (reader.copy != null) return outcome.followUp.wipe()
                askAboutBiometrics(user)
                leaveMarker(user)
                runFollowUps(gateway, outcome.followUp, user.id)
            }
            PassphraseUnlock.WrongPassphrase -> recordFailedAttempt(user.id, isOffline = reader.copy != null)
        }
    }

    /** Hands [keys] to the app. Every way to unlock ends here, and so does setup. [from]: opened without a connection. */
    private fun opened(keys: MasterKey, user: SignedInUser, from: KeyRecords? = null) {
        lockouts.remove(user.id)
        unconfirmed = from
        keyHolder.hold(keys, user.id)
        mutableState.value = SessionState(
            SessionState.Screen.UNLOCKED, user, hasRecoveryKey = state.value.hasRecoveryKey, recoveryKeyState = state.value.recoveryKeyState,
            biometricSetting = biometricSetting(user),
        )
    }

    /**
     * Before anything goes to the server: after an unlock from the copy, asks whether its records
     * still hold. When the passphrase or the key was changed on another device, the vault locks, and
     * the copy and the key behind the fingerprint go. Words on screen are saved by the lock, and
     * what waits to be sent stays queued.
     *
     * Throws when the server cannot be asked. Nothing may then be sent, and the vault stays open. From
     * any thread.
     */
    private suspend fun confirmUnlock() {
        // Again when the answer was about an earlier unlock.
        while (unconfirmed != null) {
            var failure: Exception? = AuthGatewayException(AuthGatewayException.Reason.NETWORK)
            // Not run at all once the session's scope has ended: nothing was asked then either.
            scope.launch { failure = ask().await() }.join()
            failure?.let { throw it }
        }
    }

    /** One question for all who wait for its answer. */
    private fun ask(): Deferred<Exception?> = asking?.takeIf { it.isActive } ?: scope.async { askNow() }.also { asking = it }

    /** Null when it was answered. */
    private suspend fun askNow(): Exception? {
        val (user, keys) = state.value.user to keyHolder.keys
        val records = unconfirmed
        if (gateway == null || user == null || keys == null || records == null) return null
        val started = epoch
        val fresh = try {
            gateway.metadataReader.readAccountOf(user.id)
        } catch (error: Exception) {
            rethrowCancellation(error)
            if (epoch == started && error.isSessionRejected) showSignIn()
            return error
        }
        if (epoch != started) return null
        if (records.stillHold(keys, fresh)) {
            unconfirmed = null
            return null
        }
        biometrics?.delete()
        showLocked(biometricsStart = false)
        copy.forget()
        showNotice(UnlockNotice.Message(UnlockCopy.CHANGED_ELSEWHERE))
        return null
    }

    /** The phone is online again. */
    fun connectionReturned() {
        if (unconfirmed != null) run { ask().await() }
    }

    /**
     * "Lock now". The user stays signed in. Also drops an unlock that is still running, and a
     * recovery that has not saved its new passphrase. A setup starts again at step 1, unless
     * the server may hold it: then the reader unlocks.
     *
     * Keeps the key behind the fingerprint, as the iPhone does (`DECISIONS.md`, 2026-12-15). The
     * prompt does not open by itself here: the reader has just put the notes away.
     */
    fun lock() = lock(biometricsStart = false)

    private fun lock(biometricsStart: Boolean) {
        when (screen) {
            SessionState.Screen.UNLOCKED, SessionState.Screen.LOCKED, SessionState.Screen.NEW_PASSPHRASE -> showLocked(biometricsStart)
            SessionState.Screen.SET_UP -> if (setup.mayBeSaved) showLocked(biometricsStart) else nextEpoch()
            else -> Unit
        }
    }

    private fun showLocked(biometricsStart: Boolean) {
        val hasRecoveryKey = state.value.hasRecoveryKey || setup.mayHaveRecoveryKey
        nextEpoch()
        mutableState.value = SessionState(
            SessionState.Screen.LOCKED, state.value.user, hasRecoveryKey = hasRecoveryKey, recoveryKeyState = state.value.recoveryKeyState,
        )
        offerBiometrics(biometricsStart)
    }

    // Follow-ups

    /** The account's row is on the server. Nobody waits for this, and nothing is said when it fails. */
    private fun leaveMarker(user: SignedInUser) {
        // Signed out while the row was being saved, or outdated build (skip silently).
        if (gateway == null || state.value.user != user || clientVersionGate.blocksSends) return
        marking?.cancel()
        // Set before it starts, so a sign-out finds it however early that comes.
        scope.launch(start = CoroutineStart.LAZY) {
            if (clientVersionGate.blocksSends) return@launch
            gateway.markMetadataMoved(user.id)
        }.also { marking = it }.start()
    }

    /**
     * Runs the tickets a passphrase unlock returned: the key-check upgrade first, then the
     * migration, in the web's order. Takes [tickets] over. The vault is already open, and stays
     * open whatever happens here: a run that fails or is cut short leaves the old value or a
     * complete new one, shows nothing, and is offered again by the next passphrase unlock.
     */
    private fun runFollowUps(gateway: AuthGateway, tickets: PassphraseUnlock.FollowUp, userId: LowercaseUuid) {
        if (tickets.legacyKeyCheckUpgrade == null && tickets.migration == null) return
        if (clientVersionGate.blocksSends) {
            tickets.wipe()
            return
        }
        followUp = tickets
        val started = epoch
        val previous = followUpRun
        followUpRun = run {
            try {
                // Never two at once. The earlier run was cancelled, and this one reads fresh.
                previous?.join()
                // Skip background vault migration and key-check upgrade silently when outdated;
                // the unlock itself still succeeds.
                if (clientVersionGate.blocksSends || ClientVersionGuard.blocksSends(refreshClientVersion())) {
                    return@run
                }
                tickets.legacyKeyCheckUpgrade?.let { ticket ->
                    attempt { LegacyKeyCheckUpgrade.upgrade(ticket, gateway.metadataStore(userId) { !clientVersionGate.blocksSends && epoch == started }) }
                }
                tickets.migration?.let { ticket ->
                    if (!clientVersionGate.blocksSends && !ClientVersionGuard.blocksSends(refreshClientVersion())) {
                        attempt { VaultMigration(derivation()).migrate(ticket, gateway.metadataStore(userId) { !clientVersionGate.blocksSends && epoch == started }) }
                    }
                }
            } finally {
                tickets.wipe()
            }
        }
    }

    /** One follow-up. A failure must not reach the reader, or stop the next one. */
    private suspend fun attempt(body: suspend () -> Unit) {
        try {
            body()
        } catch (error: Exception) {
            rethrowCancellation(error)
        }
    }

    // Recovery key

    /** Shows the recovery-key form on the unlock screen. */
    fun useRecoveryKey() = showUnlockForm(usesRecoveryKey = true)

    /** Back to the passphrase form. */
    fun usePassphrase() = showUnlockForm(usesRecoveryKey = false)

    private fun showUnlockForm(usesRecoveryKey: Boolean) {
        // Not while an unlock runs: its result would land on the other form.
        if (screen != SessionState.Screen.LOCKED || state.value.isWorking) return
        mutableState.update {
            it.copy(usesRecoveryKey = usesRecoveryKey, unlockNotice = null, biometricOffer = it.biometricOffer?.copy(startsItself = false))
        }
    }

    /**
     * Opens the vault with a recovery key (`unlockWithRecoveryKey` on the web). The keys are then
     * held back, [keyHolder] stays empty, and the screen asks for a new passphrase. Writes
     * nothing. A wrong key does not count towards the lockout, as on the web.
     */
    fun unlockWithRecoveryKey(recoveryKey: String): Job = run {
        val user = state.value.user
        if (gateway == null || user == null || screen != SessionState.Screen.LOCKED) return@run
        if (!state.value.usesRecoveryKey || state.value.isWorking || recoveryKey.isBlank()) return@run

        val started = nextEpoch()
        mutableState.update { it.copy(unlockNotice = null, isWorking = true) }
        val outcome = try {
            openWithRecoveryKey(recoveryKey, ExpectedUserReader(gateway.metadataReader, user.id))
        } catch (error: Exception) {
            rethrowCancellation(error)
            if (epoch == started) {
                // Never the error itself: nothing about the key belongs on screen.
                if (error.isSessionRejected) showSignIn() else showNotice(UnlockNotice.Message(RecoveryCopy.UNLOCK_FAILED))
            }
            return@run
        }
        if (epoch != started) {
            (outcome as? RecoveryUnlock.Outcome.Opened)?.pending?.discard()
            return@run
        }
        when (outcome) {
            is RecoveryUnlock.Outcome.Opened -> {
                recovery = Recovery(outcome.pending)
                mutableState.value = SessionState(
                    SessionState.Screen.NEW_PASSPHRASE, user, hasRecoveryKey = true, recoveryKeyState = state.value.recoveryKeyState,
                )
            }
            RecoveryUnlock.Outcome.InvalidKey -> showNotice(UnlockNotice.Message(RecoveryCopy.INVALID_KEY))
            RecoveryUnlock.Outcome.WrongKey -> showNotice(UnlockNotice.Message(RecoveryCopy.WRONG_KEY))
            RecoveryUnlock.Outcome.Unavailable -> showNotice(UnlockNotice.Message(RecoveryCopy.NO_RECOVERY_KEY))
        }
    }

    private suspend fun openWithRecoveryKey(recoveryKey: String, reader: AccountMetadataReader): RecoveryUnlock.Outcome {
        // Not a recovery key at all: say so without a read.
        RecoveryKey.parse(recoveryKey)?.close() ?: return RecoveryUnlock.Outcome.InvalidKey
        return RecoveryUnlock(derivation()).unlock(recoveryKey, cached = reader.readAccount(), reader = reader)
    }

    /**
     * Saves a new passphrase after a recovery-key unlock, then unlocks
     * (`setPassphraseAfterRecovery` on the web). No key reaches [keyHolder] before a read-back
     * shows the new wrap. After a failure the recovery stays open, to try again or cancel. Takes
     * both arrays over and zeroes them.
     */
    fun saveNewPassphrase(passphrase: CharArray, confirmation: CharArray): Job = run {
        try {
            saveNow(passphrase, confirmation)
        } finally {
            passphrase.fill('\u0000')
            confirmation.fill('\u0000')
        }
    }

    private suspend fun saveNow(passphrase: CharArray, confirmation: CharArray) {
        val user = state.value.user
        val current = recovery
        if (gateway == null || user == null || current == null || screen != SessionState.Screen.NEW_PASSPHRASE || state.value.isWorking) return
        PassphrasePolicy.validate(CharBuffer.wrap(passphrase))?.let { return showNewPassphraseError(it.message) }
        if (!passphrase.contentEquals(confirmation)) return showNewPassphraseError(RecoveryCopy.MISMATCH)

        // Not a new epoch: that would drop the recovery.
        val started = epoch
        mutableState.update { it.copy(newPassphraseError = null, isWorking = true) }
        val store = gateway.metadataStore(user.id) {
            // Asked right before the write is sent.
            (epoch == started).also {
                if (it) {
                    current.writeSent = true
                    // Out of date once this lands, which may happen without the app hearing of it.
                    biometrics?.delete()
                }
            }
        }
        val keys = try {
            current.keys.setPassphrase(passphrase, store)
        } catch (error: Exception) {
            rethrowCancellation(error)
            if (epoch == started) {
                if (error.isSessionRejected) showSignIn() else showNewPassphraseError(newPassphraseText(error, current.writeSent))
            }
            return
        }
        // Locked or signed out while it ran. The new passphrase may be saved; nobody gets the keys.
        if (epoch != started) return keys.wipe()
        current.keys.discard()
        recovery = null
        opened(keys, user)
    }

    /** "Cancel": back to the unlock screen, and the held-back keys are wiped. */
    fun cancelRecovery() {
        if (screen == SessionState.Screen.NEW_PASSPHRASE && !state.value.isWorking) lock()
    }

    private fun showNewPassphraseError(text: String) = mutableState.update { it.copy(newPassphraseError = text, isWorking = false) }

    /** `resetErrorMessage` in `RecoveryPassphraseReset.tsx`. */
    private fun newPassphraseText(error: Exception, writeSent: Boolean): String = when {
        error is AuthGatewayException && error.reason == AuthGatewayException.Reason.NETWORK && !writeSent -> RecoveryCopy.OFFLINE
        error is VaultProcedureException &&
            (error.reason == VaultProcedureException.Reason.CHANGED_ELSEWHERE || error.reason == VaultProcedureException.Reason.ACCOUNT_CHANGED) ->
            RecoveryCopy.CHANGED_ELSEWHERE
        else -> RecoveryCopy.MAY_NOT_HAVE_SAVED
    }

    /**
     * Makes a recovery key for the open vault (`prepareRecoveryKit` on the web). Writes nothing.
     * Throws before any key exists when the account cannot take one.
     */
    private suspend fun makeRecoveryKit(replaceExisting: Boolean): RecoveryKit {
        val user = state.value.user
        val started = epoch
        fun openKeys() = keyHolder.keys.takeIf { epoch == started } ?: throw VaultProcedureException(VaultProcedureException.Reason.DISCARDED)
        if (gateway == null || user == null || screen != SessionState.Screen.UNLOCKED) throw VaultProcedureException(VaultProcedureException.Reason.DISCARDED)
        return refusalSignsOut(started) {
            // After an unlock from the copy, the server must confirm the key first.
            confirmUnlock()
            openKeys()
            // A migration this unlock started makes the vault the key goes into.
            followUpRun?.join()
            refreshClientVersion()
            RecoveryKit.prepare(openKeys(), user.id, ExpectedUserReader(gateway.metadataReader, user.id), replaceExisting, clientVersionGate)
        }
    }

    /** Saves it, in one write that a lock or a sign-out stops. [onSend]: it goes out now, so a later failure does not mean that nothing changed. */
    private suspend fun saveRecoveryKit(kit: RecoveryKit, onSend: () -> Unit) {
        val user = state.value.user
        if (gateway == null || user == null || screen != SessionState.Screen.UNLOCKED) throw VaultProcedureException(VaultProcedureException.Reason.DISCARDED)
        val started = epoch
        refusalSignsOut(started) {
            refreshClientVersion()
            kit.commit(gateway.metadataStore(user.id) { (!clientVersionGate.blocksSends && epoch == started).also { if (it) onSend() } })
        }
    }

    /** Asks the server whether there is one. Says nothing when it cannot. */
    fun refreshRecoveryKeyState(): Job = run {
        val user = state.value.user
        if (gateway == null || user == null || screen != SessionState.Screen.UNLOCKED) return@run
        val started = epoch
        // A migration this unlock started is about to change the answer.
        followUpRun?.join()
        if (epoch != started) return@run
        attempt { refusalSignsOut(started) { gateway.metadataReader.readAccountOf(user.id) } }
    }

    private suspend fun <T> refusalSignsOut(started: Int, body: suspend () -> T): T = try {
        body()
    } catch (error: Exception) {
        rethrowCancellation(error)
        if (epoch == started && error.isSessionRejected) showSignIn()
        throw error
    }

    // Fingerprint

    /** Puts the fingerprint button on the unlock screen when a key is stored for this account. */
    private fun offerBiometrics(startsItself: Boolean) {
        val user = state.value.user ?: return
        if (biometrics?.hasItem(user.id) != true) return
        when (biometrics.availability()) {
            BiometricAvailability.AVAILABLE ->
                mutableState.update { it.copy(biometricOffer = BiometricOffer(biometrics.kind, startsItself)) }
            BiometricAvailability.NOT_ENROLLED -> dropBiometricKey(BiometricCopy.changed(biometrics.kind))
            // It may work again later.
            BiometricAvailability.UNAVAILABLE -> {}
        }
    }

    /** Deletes a stored key that must not open the notes, and says so on the unlock screen. */
    private fun dropBiometricKey(text: String) {
        biometrics?.delete()
        mutableState.update { it.copy(biometricOffer = null) }
        showNotice(UnlockNotice.Message(text))
    }

    /**
     * The unlock screen is in front. Opens the prompt if it is due: at launch, after an auto-lock,
     * and on each return to a locked app. After a prompt that ended without a match, the reader
     * taps the button.
     */
    fun startBiometricsIfDue() {
        if (state.value.biometricOffer?.startsItself == true && lockoutSecondsRemaining() == null) unlockWithBiometrics()
    }

    /**
     * Opens the vault with the key behind the fingerprint. Never from the recovery-key form or
     * while a recovery waits for its new passphrase: only the unlock screen's own form has the
     * offer. Needs a read of the account after the prompt, so a passphrase changed on another device
     * is caught. Without a connection the copy stands in for it. Writes nothing, and counts nothing
     * towards the passphrase lockout.
     */
    fun unlockWithBiometrics(): Job = run {
        val user = state.value.user
        val offer = state.value.biometricOffer
        if (gateway == null || biometrics == null || user == null || offer == null) return@run
        if (screen != SessionState.Screen.LOCKED || state.value.usesRecoveryKey || state.value.isWorking) return@run

        // A new epoch only once it opens: until then the setup check may still move the screen.
        val started = epoch
        fun isCurrent() = epoch == started && screen == SessionState.Screen.LOCKED
        mutableState.update { it.copy(unlockNotice = null, isWorking = true, biometricOffer = offer.copy(startsItself = false)) }
        val read = biometrics.read(user.id)
        if (read !is BiometricRead.Opened) {
            if (isCurrent()) {
                // Again: the app may have been away and back while the prompt was up.
                mutableState.update { it.copy(biometricOffer = offer.copy(startsItself = false)) }
                biometricsStopped(read, offer.kind)
            }
            return@run
        }
        val reader = UnlockReader(gateway, user.id)
        val mayUnlock = try {
            read.info.mayUnlock(read.keys, reader.readAccount())
        } catch (error: Exception) {
            read.keys.wipe()
            rethrowCancellation(error)
            if (isCurrent()) handleUnlockFailure(gateway, user, error)
            return@run
        }
        when {
            // Locked or signed out while it ran: nobody gets the key.
            !isCurrent() -> read.keys.wipe()
            mayUnlock -> {
                nextEpoch()
                opened(read.keys, user, from = reader.copy)
            }
            else -> {
                read.keys.wipe()
                dropBiometricKey(BiometricCopy.outOfDate(offer.kind))
            }
        }
    }

    private fun biometricsStopped(read: BiometricRead, kind: BiometricKind) = when (read) {
        is BiometricRead.Stopped -> when (read.why) {
            // Back to the passphrase form, with nothing said.
            BiometricStop.CANCELLED -> mutableState.update { it.copy(isWorking = false) }
            BiometricStop.LOCKED_OUT -> showNotice(UnlockNotice.Message(BiometricCopy.LOCKED_OUT))
            BiometricStop.FAILED -> showNotice(UnlockNotice.Message(BiometricCopy.unavailable(kind)))
        }
        else -> dropBiometricKey(BiometricCopy.changed(kind))
    }

    private fun biometricSetting(user: SignedInUser): BiometricSetting? {
        if (biometrics == null) return null
        val isOn = biometrics.hasItem(user.id)
        // A stored key can always be turned off.
        if (!isOn && biometrics.availability() != BiometricAvailability.AVAILABLE) return null
        return BiometricSetting(biometrics.kind, isOn)
    }

    /** "Use your fingerprint next time?", after a passphrase unlock, until the reader says no. */
    private fun askAboutBiometrics(user: SignedInUser) {
        val setting = state.value.biometricSetting ?: return
        if (setting.isOn || biometrics?.hasDeclined(user.id) != false) return
        mutableState.update { it.copy(biometricSetting = setting.copy(isAsking = true)) }
    }

    /** "Not now". Never asked again for this account on this phone. The setting stays. */
    fun declineBiometrics() {
        val user = state.value.user ?: return
        val setting = state.value.biometricSetting ?: return
        if (!setting.isAsking) return
        biometrics?.setDeclined(user.id, true)
        mutableState.update { it.copy(biometricSetting = setting.copy(isAsking = false)) }
    }

    /** The reader has read why turning it on failed. */
    fun dismissBiometricNote() = mutableState.update { it.copy(biometricSetting = it.biometricSetting?.copy(note = null)) }

    /**
     * Turns fingerprint unlock on or off, in the open app. On: the held key must open the key
     * check of a fresh read, and the prompt must pass. Any failure leaves it off and says why.
     */
    fun setBiometrics(on: Boolean): Job = run {
        val user = state.value.user
        val setting = state.value.biometricSetting
        if (gateway == null || biometrics == null || user == null || setting == null || setting.isWorking) return@run
        if (!on) {
            biometrics.delete()
            biometrics.setDeclined(user.id, true)
            mutableState.update { it.copy(biometricSetting = biometricSetting(user)) }
            return@run
        }
        val started = epoch
        mutableState.update { it.copy(biometricSetting = BiometricSetting(setting.kind, isOn = setting.isOn, isWorking = true)) }
        val note = try {
            // A migration still running is about to make the vault this needs.
            followUpRun?.join()
            confirmUnlock()
            storeBiometricKey(biometrics, ExpectedUserReader(gateway.metadataReader, user.id), started)
        } catch (error: Exception) {
            rethrowCancellation(error)
            if (epoch == started && error.isSessionRejected) showSignIn()
            if (error is AuthGatewayException && error.reason == AuthGatewayException.Reason.NETWORK) BiometricCopy.OFFLINE else BiometricCopy.FAILED
        }
        if (epoch != started) return@run
        if (note == null) biometrics.setDeclined(user.id, false)
        mutableState.update { it.copy(biometricSetting = biometricSetting(user)?.copy(note = note)) }
    }

    /** Null when stored, or why not. */
    private suspend fun storeBiometricKey(store: BiometricStore, reader: AccountMetadataReader, started: Int): String? {
        val account = reader.readAccount()
        val keys = keyHolder.keys
        if (epoch != started || keys == null) return BiometricCopy.FAILED
        val info = BiometricItemInfo.of(keys, account) ?: return BiometricCopy.FAILED
        return when (store.store(keys, info) { epoch == started }) {
            null -> null
            BiometricStop.CANCELLED -> BiometricCopy.NOT_CONFIRMED
            BiometricStop.LOCKED_OUT -> BiometricCopy.STILL_LOCKED_OUT
            BiometricStop.FAILED -> BiometricCopy.FAILED
        }
    }

    // Auto-lock

    private val isOpenOrOpening
        get() = screen == SessionState.Screen.UNLOCKED || screen == SessionState.Screen.NEW_PASSPHRASE ||
            screen == SessionState.Screen.SET_UP || (screen == SessionState.Screen.LOCKED && state.value.isWorking)

    /** Null when the reader chose never. No user is not such a choice. */
    private val autoLockLimit get() = state.value.user.let { if (it == null) DEFAULT_AUTO_LOCK else autoLockAfter(it.id) }

    /**
     * The app went to the background. Returns how long until it must lock, or null when it never
     * must: no key is held or on its way, or the reader turned auto-lock off. The caller sets an
     * alarm that calls [lockWhenDue] then.
     */
    fun didEnterBackground(): Duration? {
        // Put away while locked: the prompt opens by itself when the app is back.
        mutableState.update { it.copy(biometricOffer = it.biometricOffer?.copy(startsItself = !it.usesRecoveryKey)) }
        val since = backgroundedAt ?: now().also { backgroundedAt = it }
        val limit = autoLockLimit
        return if (isOpenOrOpening && limit != null) (limit - (now() - since)).coerceAtLeast(Duration.ZERO) else null
    }

    /** Locks when the app has been in the background for the auto-lock time. In front, does nothing. */
    fun lockWhenDue() {
        val since = backgroundedAt ?: return
        val limit = autoLockLimit ?: return
        if (isOpenOrOpening && now() - since >= limit) lock(biometricsStart = true)
    }

    /** The app is in front again. Checks the time too, because an alarm can be late. */
    fun didBecomeActive() {
        lockWhenDue()
        backgroundedAt = null
        connectionReturned()
        if (state.value.user != null && (screen == SessionState.Screen.SET_UP || screen == SessionState.Screen.LOCKED)) {
            scope.launch { refreshClientVersion() }
        }
    }

    // Lockout

    /** Seconds left in the current user's lockout, or null when the form is open. */
    fun lockoutSecondsRemaining(): Int? {
        val until = lockouts[state.value.user?.id]?.until ?: return null
        return ceil((until - now()).toDouble(DurationUnit.SECONDS)).toInt().takeIf { it > 0 }
    }

    private fun recordFailedAttempt(userId: LowercaseUuid, isOffline: Boolean) {
        val failed = (lockouts[userId]?.failedAttempts ?: 0) + 1
        if (failed >= UnlockCopy.MAX_FAILED_ATTEMPTS) {
            lockouts[userId] = Lockout(0, now() + UnlockCopy.LOCKOUT_SECONDS.seconds)
            showNotice(UnlockNotice.LockedOut)
        } else {
            lockouts[userId] = Lockout(failed)
            showNotice(UnlockNotice.Message(UnlockCopy.wrongPassphrase(UnlockCopy.MAX_FAILED_ATTEMPTS - failed, isOffline)))
        }
    }

    // Private

    private suspend fun enterLocked(gateway: AuthGateway, user: SignedInUser) {
        deletion.accountChanged(isSignedIn = true)
        mutableState.value = SessionState(SessionState.Screen.LOCKED, user)
        offerBiometrics(startsItself = true)
        checkSetUp(gateway, user)
    }

    /**
     * One fresh read on reaching the unlock screen: an account with no passphrase sees setup
     * before it types anything, and a session the server refuses goes back to sign-in.
     */
    private suspend fun checkSetUp(gateway: AuthGateway, user: SignedInUser) {
        val started = epoch
        val account = try {
            gateway.metadataReader.readAccountOf(user.id)
        } catch (error: Exception) {
            rethrowCancellation(error)
            // Offline or a server error: stay. Unlocking reads again and says what went wrong.
            if (epoch == started && error.isSessionRejected) showSignIn()
            return
        }
        if (epoch != started) return
        if (!account.metadata["encryption_salt"].isTruthy) {
            refreshClientVersion()
            if (epoch != started) return
            mutableState.value = SessionState(SessionState.Screen.SET_UP, user)
        }
    }

    /** Every read of this user's account that the server answers ends here, but one that a newer read or a write overtook. */
    private fun noteRecoveryKey(account: AccountMetadata) {
        // The web's test: `vault.recoveryWrap != null`.
        val wrap = (account.metadata["vault"] as? JsonObject)?.get("recoveryWrap")
        mutableState.update { it.copy(hasRecoveryKey = wrap != null && wrap !is JsonNull, recoveryKeyState = RecoveryKeyState.of(account)) }
    }

    private suspend fun handleUnlockFailure(gateway: AuthGateway, user: SignedInUser, error: Exception) {
        if (error.isSessionRejected) return showSignIn()
        val text = when {
            error is PassphraseUnlockException -> when (error.reason) {
                PassphraseUnlockException.Reason.NOT_SET_UP -> {
                    val started = epoch
                    // Shows setup, unless the account cannot be read a second time.
                    checkSetUp(gateway, user)
                    if (epoch != started || screen != SessionState.Screen.LOCKED) return
                    UnlockCopy.GENERIC
                }
                PassphraseUnlockException.Reason.INVALID_SALT -> UnlockCopy.INVALID_SALT
                PassphraseUnlockException.Reason.INCOMPLETE_KEY_CHECK -> UnlockCopy.INCOMPLETE_KEY_CHECK
                PassphraseUnlockException.Reason.UNSUPPORTED_KEY_CHECK_FORMAT -> UnlockCopy.UNSUPPORTED_KEY_CHECK_FORMAT
            }
            error is AuthGatewayException && error.reason == AuthGatewayException.Reason.NETWORK -> UnlockCopy.NETWORK
            error is AuthGatewayException && error.reason == AuthGatewayException.Reason.KEY_NOT_IN_TABLE -> UnlockCopy.KEY_NOT_IN_TABLE
            else -> UnlockCopy.GENERIC
        }
        showNotice(UnlockNotice.Message(text))
    }

    private fun showNotice(notice: UnlockNotice) = mutableState.update { it.copy(unlockNotice = notice, isWorking = false) }

    /**
     * Back to sign-in with nothing of the last user left on screen or in memory. [isLost]: the sign-in is
     * gone, and what opened the notes without a connection goes with it.
     */
    private fun showSignIn(isLost: Boolean = true) {
        nextEpoch()
        marking?.cancel()
        if (isLost) {
            biometrics?.delete()
            copy.forget()
        }
        backgroundedAt = null
        mutableState.value = SessionState(SessionState.Screen.SIGN_IN)
        deletion.accountChanged(isSignedIn = false)
    }

    private val Exception.isSessionRejected: Boolean
        get() = this is AuthGatewayException && reason == AuthGatewayException.Reason.SESSION_REJECTED

    private fun rethrowCancellation(error: Exception) {
        if (error is CancellationException) throw error
    }

    /** Refuses an account read that returns a different user from the one being unlocked. */
    private class ExpectedUserReader(private val base: AccountMetadataReader, private val userId: LowercaseUuid) : AccountMetadataReader {
        override suspend fun readAccount() = base.readAccountOf(userId)
    }

    /**
     * What an unlock reads: the account as the server has it. Only when the server gave no answer for
     * lack of a connection, the copy on this phone. An error or a refusal from the server is an answer.
     */
    private inner class UnlockReader(private val gateway: AuthGateway, private val userId: LowercaseUuid) : AccountMetadataReader {
        /** The copy, if that is what it gave. */
        var copy: KeyRecords? = null
            private set

        override suspend fun readAccount(): AccountMetadata = try {
            gateway.metadataReader.readAccountOf(userId)
        } catch (error: AuthGatewayException) {
            if (error.reason != AuthGatewayException.Reason.NETWORK) throw error
            (this@AppSession.copy.load(userId) ?: throw error).also { copy = it }.account
        }
    }

    companion object {
        /**
         * The web's default: new accounts start on the "My device" preset, which locks after an
         * hour idle (`src/lib/securityPresets.ts`). As on the iPhone, the time runs while the
         * app is in the background.
         */
        val DEFAULT_AUTO_LOCK: Duration = 1.hours
    }
}
