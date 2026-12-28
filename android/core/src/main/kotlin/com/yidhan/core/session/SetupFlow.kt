package com.yidhan.core.session

import com.yidhan.core.crypto.KeyDerivation
import com.yidhan.core.crypto.MasterKey
import com.yidhan.core.sync.ClientVersionGate
import com.yidhan.core.sync.ClientVersionGuard
import com.yidhan.core.sync.ClientVersionStatus
import com.yidhan.core.vault.AccountSetup
import com.yidhan.core.vault.PassphrasePolicy
import com.yidhan.core.vault.PassphraseSuggestion
import com.yidhan.core.vault.RecoveryKey
import com.yidhan.core.vault.VaultProcedureException
import java.nio.CharBuffer
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

data class SetupState(
    val step: Step = Step.PASSPHRASE,
    /** The passphrase step 1 offers. Null until the screen asks for one. */
    val suggestion: String? = null,
    /** Shown once, in step 2. Gone as soon as the save is confirmed. */
    val recoveryKey: String? = null,
    val error: String? = null,
    val isWorking: Boolean = false,
    /** The save reached the wire. It may have landed, so this setup can only be retried. */
    val writeSent: Boolean = false,
) {
    enum class Step {
        PASSPHRASE,
        RECOVERY_KEY,

        /** The recovery key typed back. Saving sends the one write. */
        CONFIRM_RECOVERY_KEY,

        /** The save is confirmed. The keys wait for "Open my notes". */
        DONE,
    }

    /** Two of these are secrets. */
    override fun toString() = "SetupState($step)"
}

/**
 * New account setup on the phone (`PassphraseSetup.tsx`, `RecoveryKeyKit.tsx`): a passphrase,
 * the recovery key shown and typed back, then the notes. [AccountSetup] does the work.
 *
 * Nothing is written before the recovery key is typed back, and then everything is, in one
 * write. No key reaches the app before a read-back shows that write.
 *
 * [AppSession] owns this, calls [drop] on every lock, sign-out and change of account, and shows
 * it only while its screen is [SessionState.Screen.SET_UP]. A result that arrives after a [drop]
 * is wiped. Same thread as [AppSession].
 */
class SetupFlow internal constructor(
    private val gateway: AuthGateway?,
    /** Null when the setup screen is not the one showing: every function then does nothing. */
    private val user: () -> SignedInUser?,
    private val derivation: suspend () -> KeyDerivation,
    private val run: (suspend () -> Unit) -> Job,
    private val onOpen: (MasterKey) -> Unit,
    private val onSetUpElsewhere: () -> Unit,
    private val onSessionRefused: () -> Unit,
    /** The server holds the setup of this user. */
    private val onStored: (SignedInUser) -> Unit,
    private val clientVersionGate: ClientVersionGate = ClientVersionGate(),
    private val refreshClientVersion: suspend () -> ClientVersionStatus = { clientVersionGate.status },
) {
    private val mutableState = MutableStateFlow(SetupState())
    val state: StateFlow<SetupState> = mutableState.asStateFlow()

    /** The setup between step 1 and the confirmed save. */
    internal var setup: AccountSetup? = null
        private set

    /** What a confirmed save returned, until "Open my notes". */
    internal var keys: MasterKey? = null
        private set
    private var generation = 0

    /** The server holds this setup, or may. */
    internal val mayBeSaved get() = state.value.step == SetupState.Step.DONE || state.value.writeSent

    private fun isOn(step: SetupState.Step) = user() != null && state.value.step == step && !state.value.isWorking

    /** Puts everything away, back to step 1. */
    internal fun drop() {
        generation++
        setup?.discard()
        setup = null
        keys?.wipe()
        keys = null
        mutableState.value = SetupState()
    }

    // Step 1

    /** Draws a suggestion if there is none, so turning the phone does not change it. */
    fun showSuggestion() {
        if (state.value.suggestion == null) newSuggestion()
    }

    /** "Another one". */
    fun newSuggestion() {
        if (isOn(SetupState.Step.PASSPHRASE)) mutableState.update { it.copy(suggestion = PassphraseSuggestion.make()) }
    }

    /** Continue with the suggestion. */
    fun useSuggestion(): Job = run {
        val suggestion = state.value.suggestion?.toCharArray() ?: return@run
        try {
            prepare(suggestion, suggestion)
        } finally {
            suggestion.fill('\u0000')
        }
    }

    /** Continue with the reader's own. Takes both arrays over and zeroes them. */
    fun usePassphrase(passphrase: CharArray, confirmation: CharArray): Job = run {
        try {
            prepare(passphrase, confirmation)
        } finally {
            passphrase.fill('\u0000')
            confirmation.fill('\u0000')
        }
    }

    /** Makes the vault and the recovery key in memory. Writes nothing. */
    private suspend fun prepare(passphrase: CharArray, confirmation: CharArray) {
        val user = user()
        if (user == null || !isOn(SetupState.Step.PASSPHRASE)) return
        if (clientVersionGate.blocksSends) return
        PassphrasePolicy.validate(CharBuffer.wrap(passphrase))?.let { return showError(it.message) }
        if (!passphrase.contentEquals(confirmation)) return showError(SetupCopy.MISMATCH)

        val started = generation
        mutableState.update { it.copy(error = null, isWorking = true) }
        val status = refreshClientVersion()
        if (generation != started) return
        if (ClientVersionGuard.blocksSends(status) || clientVersionGate.blocksSends) {
            mutableState.update { it.copy(isWorking = false) }
            return
        }
        val prepared = try {
            AccountSetup.prepare(passphrase, user.id, derivation())
        } catch (error: Exception) {
            if (error is CancellationException) throw error
            if (generation == started) showError(SetupCopy.FAILED)
            return
        }
        if (generation != started) return prepared.discard()
        setup = prepared
        mutableState.value = SetupState(SetupState.Step.RECOVERY_KEY, recoveryKey = prepared.recoveryKeyText)
    }

    // Step 2

    /** "I've saved it". */
    fun confirmRecoveryKey() = move(SetupState.Step.RECOVERY_KEY, SetupState.Step.CONFIRM_RECOVERY_KEY)

    /** "Show the key again". */
    fun showRecoveryKeyAgain() = move(SetupState.Step.CONFIRM_RECOVERY_KEY, SetupState.Step.RECOVERY_KEY)

    private fun move(from: SetupState.Step, to: SetupState.Step) {
        if (isOn(from)) mutableState.update { it.copy(step = to, error = null) }
    }

    /** "Back". The next Continue makes a new recovery key. Not once a save was sent. */
    fun backToPassphrase() {
        val isStepTwo = isOn(SetupState.Step.RECOVERY_KEY) || isOn(SetupState.Step.CONFIRM_RECOVERY_KEY)
        if (isStepTwo && !state.value.writeSent) drop()
    }

    /**
     * "Save recovery key": sends the one write. After a failure the setup stays, and a retry
     * writes the same wraps or finds that the last write landed.
     */
    fun save(typedRecoveryKey: String): Job = run {
        val user = user()
        val current = setup
        val shown = state.value.recoveryKey
        if (gateway == null || user == null || current == null || shown == null) return@run
        if (!isOn(SetupState.Step.CONFIRM_RECOVERY_KEY)) return@run
        if (!RecoveryKey.textsMatch(typedRecoveryKey, shown)) return@run showError(SetupCopy.KEY_NOT_MATCHING_YET)

        val started = generation
        mutableState.update { it.copy(error = null, isWorking = true) }
        val status = refreshClientVersion()
        if (generation != started) return@run
        if (ClientVersionGuard.blocksSends(status) || clientVersionGate.blocksSends) {
            mutableState.update { it.copy(isWorking = false) }
            return@run
        }
        val store = gateway.accountSetupStore(user.id) {
            // Asked right before the write is sent.
            (!clientVersionGate.blocksSends && generation == started).also { if (it) mutableState.update { state -> state.copy(writeSent = true) } }
        }
        val saved = try {
            current.commit(store)
        } catch (error: Exception) {
            if (error is CancellationException) throw error
            if (generation == started) saveFailed(error)
            return@run
        } finally {
            // Also when a lock put this setup away meanwhile.
            if (current.isStored) onStored(user)
        }
        // Locked or signed out while it ran. The account is set up; the keys go nowhere.
        if (generation != started) return@run saved.wipe()
        current.discard()
        setup = null
        keys = saved
        mutableState.value = SetupState(SetupState.Step.DONE)
    }

    private fun saveFailed(error: Exception) {
        val procedure = (error as? VaultProcedureException)?.reason
        val auth = (error as? AuthGatewayException)?.reason
        when {
            // Another device finished first. Nothing was written over it.
            procedure == VaultProcedureException.Reason.ALREADY_SET_UP || auth == AuthGatewayException.Reason.KEY_NOT_IN_TABLE -> onSetUpElsewhere()
            auth == AuthGatewayException.Reason.SESSION_REJECTED -> onSessionRefused()
            state.value.writeSent -> showError(SetupCopy.NOT_SAVED_YET)
            procedure == VaultProcedureException.Reason.CHANGED_ELSEWHERE -> showError(SetupCopy.CHANGED_WHILE_SAVING)
            auth == AuthGatewayException.Reason.NETWORK -> showError(SetupCopy.OFFLINE)
            else -> showError(SetupCopy.FAILED)
        }
    }

    // Step 3

    /** "Open my notes". */
    fun open() {
        val saved = keys ?: return
        if (!isOn(SetupState.Step.DONE)) return
        keys = null
        onOpen(saved)
        mutableState.value = SetupState()
    }

    private fun showError(text: String) = mutableState.update { it.copy(error = text, isWorking = false) }
}
