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
import com.yidhan.core.vault.AccountMetadataReader
import com.yidhan.core.vault.LegacyKeyCheckUpgrade
import com.yidhan.core.vault.PassphrasePolicy
import com.yidhan.core.vault.PassphraseUnlock
import com.yidhan.core.vault.PassphraseUnlockException
import com.yidhan.core.vault.PendingRecovery
import com.yidhan.core.vault.RecoveryKey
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
import kotlinx.coroutines.Job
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
    /** The unlock screen shows the recovery-key form in place of the passphrase form. */
    val usesRecoveryKey: Boolean = false,
    /**
     * The account holds a recovery wrap, as of the read on reaching the unlock screen. Only for
     * the wording: the recovery-key form is always offered, as on the web.
     */
    val hasRecoveryKey: Boolean = false,
    val newPassphraseError: String? = null,
    /** On the unlock screen. Null when no fingerprint opens this account here. */
    val biometricOffer: BiometricOffer? = null,
    /** In the open app. Null when the phone cannot do it. */
    val biometricSetting: BiometricSetting? = null,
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
 * It writes to the account in two places: the follow-ups of a passphrase unlock (the key-check
 * upgrade and the migration), and the new passphrase after a recovery-key unlock. An account
 * with a vault and a current key check is never written to by a passphrase unlock.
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
    private val gateway: AuthGateway?,
    private val scope: CoroutineScope,
    private val unlocker: Unlocker,
    /** A clock that only moves forward, and keeps counting while the phone sleeps. */
    private val now: () -> Duration,
    /** Argon2id for the recovery key and the migration. Loading it may take time. */
    private val derivation: suspend () -> KeyDerivation,
    private val autoLockAfter: Duration = DEFAULT_AUTO_LOCK,
    /** Null: no fingerprint unlock. */
    private val biometrics: BiometricStore? = null,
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
    private var hasStarted = false
    private var backgroundedAt: Duration? = null

    /**
     * The server sign-out still running. A sign-in waits for it, so a late logout cannot end
     * the session that sign-in creates.
     */
    private var pendingSignOut: Job? = null

    /** The tickets of the follow-ups running now, and the run itself. */
    private var followUp: PassphraseUnlock.FollowUp? = null
    private var followUpRun: Job? = null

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

    private fun nextEpoch(): Int {
        keyHolder.clear()
        followUp?.wipe()
        followUp = null
        followUpRun?.cancel()
        recovery?.keys?.discard()
        recovery = null
        return ++epoch
    }

    /** Runs [body] up to its first wait before returning, so a second tap sees `isWorking`. */
    private fun run(body: suspend () -> Unit): Job = scope.launch(start = CoroutineStart.UNDISPATCHED) { body() }

    // Launch

    /** Restores a stored session. Runs once, however often it is called. */
    fun start(): Job = run {
        if (gateway == null || hasStarted) return@run
        hasStarted = true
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
    }

    // Sign-in and sign-out

    fun signIn(email: String, password: String): Job = run {
        if (gateway == null || screen != SessionState.Screen.SIGN_IN || state.value.isWorking) return@run
        val address = email.trim()
        if (address.isEmpty() || password.isEmpty()) return@run
        val started = nextEpoch()
        mutableState.update { it.copy(signInError = null, isWorking = true) }
        pendingSignOut?.join()
        if (epoch != started) return@run
        val user = try {
            gateway.signIn(address, password)
        } catch (error: Exception) {
            rethrowCancellation(error)
            if (epoch == started) mutableState.update { it.copy(signInError = SignInErrorText.of(error), isWorking = false) }
            return@run
        }
        if (epoch == started) enterLocked(gateway, user)
    }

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
                opened(outcome.keys, user)
                askAboutBiometrics(user)
                runFollowUps(gateway, outcome.followUp, passphrase, user.id)
            }
            PassphraseUnlock.WrongPassphrase -> recordFailedAttempt(user.id)
        }
    }

    /** Hands [keys] to the app. Every way to unlock ends here. */
    private fun opened(keys: MasterKey, user: SignedInUser) {
        lockouts.remove(user.id)
        keyHolder.hold(keys, user.id)
        mutableState.value = SessionState(
            SessionState.Screen.UNLOCKED, user, hasRecoveryKey = state.value.hasRecoveryKey, biometricSetting = biometricSetting(user),
        )
    }

    /**
     * "Lock now". The user stays signed in. Also drops an unlock that is still running, and a
     * recovery that has not saved its new passphrase.
     *
     * Keeps the key behind the fingerprint, as the iPhone does (`DECISIONS.md`, 2026-12-15). The
     * prompt does not open by itself here: the reader has just put the notes away.
     */
    fun lock() = lock(biometricsStart = false)

    private fun lock(biometricsStart: Boolean) {
        if (screen !in listOf(SessionState.Screen.UNLOCKED, SessionState.Screen.LOCKED, SessionState.Screen.NEW_PASSPHRASE)) return
        nextEpoch()
        mutableState.value = SessionState(SessionState.Screen.LOCKED, state.value.user, hasRecoveryKey = state.value.hasRecoveryKey)
        offerBiometrics(biometricsStart)
    }

    // Follow-ups

    /**
     * Runs the tickets a passphrase unlock returned: the key-check upgrade first, then the
     * migration, in the web's order. Takes [tickets] over. The vault is already open, and stays
     * open whatever happens here: a run that fails or is cut short leaves the old value or a
     * complete new one, shows nothing, and is offered again by the next passphrase unlock.
     */
    private fun runFollowUps(gateway: AuthGateway, tickets: PassphraseUnlock.FollowUp, passphrase: CharArray, userId: LowercaseUuid) {
        if (tickets.legacyKeyCheckUpgrade == null && tickets.migration == null) return
        followUp = tickets
        val started = epoch
        // The caller zeroes its own once the unlock returns.
        val ownPassphrase = passphrase.copyOf()
        val previous = followUpRun
        followUpRun = run {
            try {
                // Never two at once. The earlier run was cancelled, and this one reads fresh.
                previous?.join()
                tickets.legacyKeyCheckUpgrade?.let { ticket ->
                    attempt { LegacyKeyCheckUpgrade.upgrade(ticket, gateway.metadataStore(userId) { epoch == started }) }
                }
                tickets.migration?.let { ticket ->
                    attempt { VaultMigration(derivation()).migrate(ticket, ownPassphrase, gateway.metadataStore(userId) { epoch == started }) }
                }
            } finally {
                ownPassphrase.fill('\u0000')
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
                mutableState.value = SessionState(SessionState.Screen.NEW_PASSPHRASE, user, hasRecoveryKey = true)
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
     * offer. Needs a fresh read of the account, so a passphrase changed on another device is
     * caught. Writes nothing, and counts nothing towards the passphrase lockout.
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
        val mayUnlock = try {
            read.info.mayUnlock(read.keys, ExpectedUserReader(gateway.metadataReader, user.id).readAccount())
        } catch (error: Exception) {
            read.keys.wipe()
            rethrowCancellation(error)
            if (isCurrent()) handleUnlockFailure(error)
            return@run
        }
        when {
            // Locked or signed out while it ran: nobody gets the key.
            !isCurrent() -> read.keys.wipe()
            mayUnlock -> {
                nextEpoch()
                opened(read.keys, user)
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

    /** The app went to the background. */
    fun didEnterBackground() {
        // Put away while locked: the prompt opens by itself when the app is back.
        mutableState.update { it.copy(biometricOffer = it.biometricOffer?.copy(startsItself = !it.usesRecoveryKey)) }
        if (backgroundedAt == null) backgroundedAt = now()
    }

    /** The app is in front again. Locks when it was away for the auto-lock time or longer. */
    fun didBecomeActive() {
        val since = backgroundedAt ?: return
        backgroundedAt = null
        val isOpenOrOpening = screen == SessionState.Screen.UNLOCKED || screen == SessionState.Screen.NEW_PASSPHRASE ||
            (screen == SessionState.Screen.LOCKED && state.value.isWorking)
        if (isOpenOrOpening && now() - since >= autoLockAfter) lock(biometricsStart = true)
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
        offerBiometrics(startsItself = true)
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
        if (epoch != started) return
        if (!account.metadata["encryption_salt"].isTruthy) return showNeedsWebSetup()
        // The web's test: `vault.recoveryWrap != null`.
        val wrap = (account.metadata["vault"] as? JsonObject)?.get("recoveryWrap")
        if (wrap != null && wrap !is JsonNull) mutableState.update { it.copy(hasRecoveryKey = true) }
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
        biometrics?.delete()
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
