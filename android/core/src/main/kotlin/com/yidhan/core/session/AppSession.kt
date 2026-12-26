package com.yidhan.core.session

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.vault.AccountMetadataReader
import com.yidhan.core.vault.PassphraseUnlock
import com.yidhan.core.vault.PassphraseUnlockException
import com.yidhan.core.vault.isTruthy
import com.yidhan.core.vault.readAccountOf
import kotlin.math.ceil
import kotlin.time.Duration
import kotlin.time.Duration.Companion.hours
import kotlin.time.Duration.Companion.seconds
import kotlin.time.DurationUnit
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

/** What the unlock form shows under the field. */
sealed interface UnlockNotice {
    data class Message(val text: String) : UnlockNotice

    /** Five wrong passphrases in a row. The text counts down: [AppSession.lockoutSecondsRemaining]. */
    data object LockedOut : UnlockNotice
}

data class SessionState(
    val screen: Screen,
    val user: SignedInUser? = null,
    val signInError: String? = null,
    val unlockNotice: UnlockNotice? = null,
    /** A sign-in or an unlock is running. */
    val isWorking: Boolean = false,
    /** The provider whose browser sign-in is running. [isWorking] is true with it. */
    val oauthProvider: OAuthProvider? = null,
) {
    enum class Screen {
        /** No project host or key in this build. No network call is made. */
        NOT_CONFIGURED,

        /** Restoring a stored session at launch. */
        STARTING,
        SIGN_IN,

        /** The account has no `encryption_salt`. Setup happens on the web. */
        NEEDS_WEB_SETUP,
        LOCKED,
        UNLOCKED,
    }
}

/** The unlock procedure. Tests wrap the real one to see the keys it returns. */
fun interface Unlocker {
    suspend fun unlock(passphrase: CharArray, reader: AccountMetadataReader): PassphraseUnlock.Outcome
}

/**
 * The app's sign-in and vault state (`AppSession.swift`): sign in, unlock with a passphrase,
 * lock, auto-lock, sign out.
 *
 * It never writes to the account. An unlock's follow-up tickets (the migration and the
 * key-check upgrade) are wiped unused; running them comes with K6-1.
 *
 * Every change of user or vault state moves [epoch], and every move wipes the held keys. A
 * sign-in or unlock started under an older epoch drops its result when it finishes, so an
 * unlock still running when the reader locks or signs out hands its keys to nobody.
 *
 * Not thread-safe: [scope] must run on one thread, the main thread in the app, and every
 * function is called there. The scope must outlive any screen, or turning the phone would
 * cancel an unlock.
 */
class AppSession(
    /** Null when the build has no configuration. The session then does nothing. */
    private val gateway: AuthGateway?,
    private val scope: CoroutineScope,
    private val unlocker: Unlocker,
    /** A clock that only moves forward, and keeps counting while the phone sleeps. */
    private val now: () -> Duration,
    private val autoLockAfter: Duration = DEFAULT_AUTO_LOCK,
    /** The browser sign-in the app is waiting for. Empty means every callback is ignored. */
    private val oauthRequest: OAuthRequestStore = MemoryOAuthRequestStore(),
) {
    private val mutableState = MutableStateFlow(
        SessionState(if (gateway == null) SessionState.Screen.NOT_CONFIGURED else SessionState.Screen.STARTING),
    )
    val state: StateFlow<SessionState> = mutableState.asStateFlow()

    /** The open vault's keys. Tests assert on this, not on the screen. */
    val keyHolder = VaultKeyHolder()

    private class Lockout(val failedAttempts: Int, val until: Duration? = null)

    /** By user, so a lockout outlasts a sign-out and never falls on another account. */
    private val lockouts = mutableMapOf<LowercaseUuid, Lockout>()
    private var epoch = 0
    private var launch: Job? = null
    private var backgroundedAt: Duration? = null

    /**
     * The server sign-out still running. A sign-in waits for it, so a late logout cannot end
     * the session that sign-in creates.
     */
    private var pendingSignOut: Job? = null

    /** Codes that have already come back. None is looked at twice, whatever became of it. */
    private val seenCodes = mutableSetOf<String>()

    private val screen get() = state.value.screen

    private fun nextEpoch(): Int {
        keyHolder.clear()
        oauthRequest.clear()
        return ++epoch
    }

    /** Runs [body] up to its first wait before returning, so a second tap sees `isWorking`. */
    private fun run(body: suspend () -> Unit): Job = scope.launch(start = CoroutineStart.UNDISPATCHED) { body() }

    // Launch

    /** Restores a stored session. Runs once, however often it is called. */
    fun start(): Job = launch ?: run {
        if (gateway == null) return@run
        val started = nextEpoch()
        val restored = try {
            gateway.restoreSession()
        } catch (error: Exception) {
            rethrowCancellation(error)
            // The gateway has already cleared a refused session. Any other failure lands on
            // sign-in too; a new sign-in replaces whatever is stored.
            null
        }
        if (epoch != started) return@run
        if (restored == null) showSignIn() else enterLocked(gateway, restored)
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
        if (epoch == started) enterLocked(gateway, user)
    }

    private fun showSignInError(text: String) =
        mutableState.update { it.copy(signInError = text, isWorking = false, oauthProvider = null) }

    /**
     * Clears the keys and the screen first, then ends the session on the server. The returned
     * job ends when the server has answered or could not be reached.
     */
    fun signOut(): Job {
        val leaving = screen != SessionState.Screen.NOT_CONFIGURED && screen != SessionState.Screen.SIGN_IN
        if (gateway == null || !leaving) return run {}
        showSignIn()
        val previous = pendingSignOut
        return run {
            previous?.join()
            gateway.signOut()
        }.also { pendingSignOut = it }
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
        val outcome = try {
            unlocker.unlock(passphrase, ExpectedUserReader(gateway.metadataReader, user.id))
        } catch (error: Exception) {
            rethrowCancellation(error)
            if (epoch == started) handleUnlockFailure(error)
            return
        }
        // Locked or signed out while it ran: nobody gets the keys, and they are wiped.
        if (epoch != started) return outcome.close()
        when (outcome) {
            is PassphraseUnlock.Unlocked -> {
                outcome.followUp.wipe()
                lockouts.remove(user.id)
                keyHolder.hold(outcome.keys, user.id)
                mutableState.value = SessionState(SessionState.Screen.UNLOCKED, user)
            }
            PassphraseUnlock.WrongPassphrase -> recordFailedAttempt(user.id)
        }
    }

    /** "Lock now". The user stays signed in. Also drops an unlock that is still running. */
    fun lock() {
        if (screen != SessionState.Screen.UNLOCKED && screen != SessionState.Screen.LOCKED) return
        nextEpoch()
        mutableState.value = SessionState(SessionState.Screen.LOCKED, state.value.user)
    }

    // Auto-lock

    /** The app went to the background. */
    fun didEnterBackground() {
        if (backgroundedAt == null) backgroundedAt = now()
    }

    /** The app is in front again. Locks when it was away for the auto-lock time or longer. */
    fun didBecomeActive() {
        val since = backgroundedAt ?: return
        backgroundedAt = null
        val isOpenOrOpening = screen == SessionState.Screen.UNLOCKED ||
            (screen == SessionState.Screen.LOCKED && state.value.isWorking)
        if (isOpenOrOpening && now() - since >= autoLockAfter) lock()
    }

    // Lockout

    /** Seconds left in the current user's lockout, or null when the form is open. */
    fun lockoutSecondsRemaining(): Int? {
        val until = lockouts[state.value.user?.id]?.until ?: return null
        return ceil((until - now()).toDouble(DurationUnit.SECONDS)).toInt().takeIf { it > 0 }
    }

    private fun recordFailedAttempt(userId: LowercaseUuid) {
        val failed = (lockouts[userId]?.failedAttempts ?: 0) + 1
        if (failed >= UnlockCopy.MAX_FAILED_ATTEMPTS) {
            lockouts[userId] = Lockout(0, now() + UnlockCopy.LOCKOUT_SECONDS.seconds)
            showNotice(UnlockNotice.LockedOut)
        } else {
            lockouts[userId] = Lockout(failed)
            showNotice(UnlockNotice.Message(UnlockCopy.wrongPassphrase(UnlockCopy.MAX_FAILED_ATTEMPTS - failed)))
        }
    }

    // Private

    private suspend fun enterLocked(gateway: AuthGateway, user: SignedInUser) {
        mutableState.value = SessionState(SessionState.Screen.LOCKED, user)
        checkSetUp(gateway, user)
    }

    /**
     * One fresh read on reaching the unlock screen: an account with no passphrase sees "Finish
     * setup on the web" before it types anything, and a session the server refuses goes back
     * to sign-in.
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
        if (epoch == started && !account.metadata["encryption_salt"].isTruthy) showNeedsWebSetup()
    }

    private fun handleUnlockFailure(error: Exception) {
        if (error.isSessionRejected) return showSignIn()
        val text = when {
            error is PassphraseUnlockException -> when (error.reason) {
                PassphraseUnlockException.Reason.NOT_SET_UP -> return showNeedsWebSetup()
                PassphraseUnlockException.Reason.INVALID_SALT -> UnlockCopy.INVALID_SALT
                PassphraseUnlockException.Reason.INCOMPLETE_KEY_CHECK -> UnlockCopy.INCOMPLETE_KEY_CHECK
                PassphraseUnlockException.Reason.UNSUPPORTED_KEY_CHECK_FORMAT -> UnlockCopy.UNSUPPORTED_KEY_CHECK_FORMAT
            }
            error is AuthGatewayException && error.reason == AuthGatewayException.Reason.NETWORK -> UnlockCopy.NETWORK
            else -> UnlockCopy.GENERIC
        }
        showNotice(UnlockNotice.Message(text))
    }

    private fun showNotice(notice: UnlockNotice) = mutableState.update { it.copy(unlockNotice = notice, isWorking = false) }

    private fun showNeedsWebSetup() {
        mutableState.value = SessionState(SessionState.Screen.NEEDS_WEB_SETUP, state.value.user)
    }

    /** Back to sign-in with nothing of the last user left on screen or in memory. */
    private fun showSignIn() {
        nextEpoch()
        backgroundedAt = null
        mutableState.value = SessionState(SessionState.Screen.SIGN_IN)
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

    companion object {
        /**
         * The web's default: new accounts start on the "My device" preset, which locks after an
         * hour idle (`src/lib/securityPresets.ts`). As on the iPhone, the time runs while the
         * app is in the background.
         */
        val DEFAULT_AUTO_LOCK: Duration = 1.hours
    }
}
