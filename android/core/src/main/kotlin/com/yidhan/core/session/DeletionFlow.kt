package com.yidhan.core.session

import java.time.Clock
import java.time.Instant
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

data class DeletionState(
    /** What covers the app. Null: nothing. */
    val step: Step? = null,
    val isWorking: Boolean = false,
    val error: String? = null,
    /** One line at the top of any screen: the farewell, or "Welcome home". */
    val banner: String? = null,
) {
    sealed interface Step {
        /** "Letting go", while the account is read, or when that failed. */
        data object Opening : Step

        /** "Letting go", with the date and the warning. */
        data class Explain(val releaseAt: Instant, val identity: DeletionIdentity) : Step

        /** Over "Letting go", after "Let go": what the sign-out at the end would lose. */
        data class AskUnsent(val work: UnsentWork, val explain: Explain) : Step

        /** "Confirm it's you". */
        data class Confirm(
            val identity: DeletionIdentity,
            val codeSent: Boolean = false,
            /** The reader chose "Let go anyway". It ends with this step. */
            val evenUnsent: Boolean = false,
        ) : Step

        /** "Welcome back": a request is waiting, to cancel or to leave as it is. */
        data class WelcomeBack(val request: AccountDeletionStatus) : Step
    }
}

/**
 * Asking for the account to be deleted, and changing one's mind (`LettingGoModal.tsx`,
 * `ReAuthModal.tsx`, `WelcomeBackPrompt.tsx`; `AccountDeletionModel.swift`).
 *
 * The server checks the password or the emailed code, and gives a token only then; nothing else
 * counts as proof. A request that succeeds signs out, as on the web. That deletes the notes on this
 * phone, so it asks before the proof when some of them are not on the server, as a sign-out does.
 *
 * [AppSession] owns this. [vaultClosed] closes "Letting go" and "Confirm it's you", so a token
 * made before a lock is never sent. "Welcome back" stays over a lock, because it works on the
 * unlock screen. [accountChanged] drops everything. Same thread as [AppSession].
 */
class DeletionFlow internal constructor(
    private val gateway: AccountDeletionGateway?,
    private val user: () -> SignedInUser?,
    private val run: (suspend () -> Unit) -> Job,
    /** What this phone holds of the user and the server does not. */
    private val unsentWork: suspend () -> UnsentWork,
    private val onSignOut: (evenUnsent: Boolean) -> Unit,
    /** The reader's own sign-out, which may ask something first. */
    private val onLeave: () -> Unit,
    private val onSessionRefused: () -> Unit,
    private val clock: Clock = Clock.systemUTC(),
) {
    private val mutableState = MutableStateFlow(DeletionState())
    val state: StateFlow<DeletionState> = mutableState.asStateFlow()

    /** Moves whenever what is running must not be heard from again. */
    private var generation = 0

    /** Moves with everything that knows the status better than a read still on its way. */
    private var statusReads = 0
    private var hasCheckedThisSignIn = false

    private val step get() = state.value.step

    // Called by AppSession

    internal fun accountChanged(isSignedIn: Boolean) {
        generation++
        statusReads++
        hasCheckedThisSignIn = false
        // The farewell stays on the sign-in screen until someone signs in.
        mutableState.value = DeletionState(banner = state.value.banner.takeIf { !isSignedIn })
    }

    internal fun vaultClosed() {
        if (step == null || step is DeletionState.Step.WelcomeBack) return
        closeFlow()
    }

    private fun closeFlow() {
        generation++
        mutableState.value = DeletionState(banner = state.value.banner)
    }

    // After a sign-in

    /**
     * Shows "Welcome back" when a request is waiting. Reads once for each sign-in or restored
     * session. As on the web, a read that fails says nothing; it is tried again next time.
     */
    fun checkAfterSignIn(): Job = run {
        val user = user()
        if (gateway == null || user == null || hasCheckedThisSignIn) return@run
        hasCheckedThisSignIn = true
        val read = ++statusReads
        val found = try {
            gateway.status(user.id)
        } catch (error: Exception) {
            rethrowCancellation(error)
            if (read == statusReads) hasCheckedThisSignIn = false
            return@run
        }
        // Something newer is on screen, or happened since.
        if (read == statusReads && step == null && found?.isActive == true) show(DeletionState.Step.WelcomeBack(found))
    }

    /** "Stay": cancels the request. */
    fun stay(): Job = run {
        val user = user()
        if (gateway == null || user == null || step !is DeletionState.Step.WelcomeBack) return@run
        work({ gateway.cancel(user.id) }) {
            statusReads++
            mutableState.value = DeletionState(banner = DeletionCopy.WELCOME_HOME)
        }
    }

    /** "Continue letting go": signs out and leaves the request as it is. */
    fun continueLettingGo() {
        if (step is DeletionState.Step.WelcomeBack && !state.value.isWorking) onLeave()
    }

    // Letting go

    /**
     * "Let go of Yidhan", and "Try again" when that failed. Reads the account first: when a
     * request is already waiting, it shows that one and asks for no other.
     */
    fun begin(): Job = run {
        val user = user()
        if (gateway == null || user == null || (step != null && step != DeletionState.Step.Opening)) return@run
        if (state.value.isWorking) return@run
        show(DeletionState.Step.Opening)
        statusReads++
        work(
            body = {
                val waiting = gateway.status(user.id)?.takeIf { it.isActive }
                if (waiting != null) {
                    DeletionState.Step.WelcomeBack(waiting)
                } else {
                    DeletionState.Step.Explain(clock.instant() + DeletionCopy.GRACE, gateway.identity(user.id))
                }
            },
            onSuccess = ::show,
        )
    }

    /** "Let go": on to "Confirm it's you", past a question when something is unsent. */
    fun letGo(): Job = run {
        val explain = step as? DeletionState.Step.Explain ?: return@run
        work(unsentWork) { work ->
            // The sign-out looks again before it deletes: something may have come in since.
            show(if (work == UnsentWork.Nothing) DeletionState.Step.Confirm(explain.identity) else DeletionState.Step.AskUnsent(work, explain))
        }
    }

    /** "Let go anyway". */
    fun letGoAnyway() {
        (step as? DeletionState.Step.AskUnsent)?.let { show(DeletionState.Step.Confirm(it.explain.identity, evenUnsent = true)) }
    }

    /** "Cancel". Not while a password or a code is on its way. */
    fun cancel() {
        val isBusy = state.value.isWorking && step is DeletionState.Step.Confirm
        if (!isBusy) vaultClosed()
    }

    /** "Send code", for an account that has no password. */
    fun sendCode(): Job = run {
        val user = user()
        val confirm = step as? DeletionState.Step.Confirm
        if (gateway == null || user == null || confirm == null || !confirm.identity.usesCode || confirm.codeSent) return@run
        work({ gateway.sendCode(user.id) }) { show(confirm.copy(codeSent = true)) }
    }

    /**
     * "Confirm": the server checks [secret], the password or the code, and the token it returns
     * goes straight into the request. Then the app signs out.
     */
    fun confirm(secret: String): Job = run {
        val user = user()
        val confirm = step as? DeletionState.Step.Confirm
        if (gateway == null || user == null || confirm == null || state.value.isWorking) return@run
        val usesCode = confirm.identity.usesCode
        if (usesCode && !confirm.codeSent) return@run
        if (secret.isBlank()) return@run showError(if (usesCode) DeletionCopy.EMPTY_CODE else DeletionCopy.EMPTY_PASSWORD)

        val started = generation
        var isVerified = false
        work(
            body = {
                val confirmation = if (usesCode) gateway.confirmCode(user.id, secret.trim()) else gateway.confirmPassword(user.id, secret)
                // Closed while the server checked: the token goes nowhere.
                if (generation != started) throw CancellationException()
                isVerified = true
                request(gateway, confirmation)
            },
            // A code works once, so the next try needs a new one.
            onFailure = { if (usesCode && isVerified) mutableState.update { it.copy(step = confirm.copy(codeSent = false)) } },
        ) { request ->
            mutableState.value = DeletionState(banner = DeletionCopy.farewell(DeletionCopy.date(request.releaseAt)))
            onSignOut(confirm.evenUnsent)
        }
    }

    /** The answer can be lost after the server took the request, so a failure looks again. */
    private suspend fun request(gateway: AccountDeletionGateway, confirmation: DeletionConfirmation): AccountDeletionStatus = try {
        gateway.request(confirmation)
    } catch (error: AuthGatewayException) {
        if (error.reason == AuthGatewayException.Reason.SESSION_REJECTED) throw error
        val found = try {
            gateway.status(confirmation.userId)
        } catch (_: AuthGatewayException) {
            null
        }
        found?.takeIf { it.isActive } ?: throw error
    }

    // The banner

    /** Hides the banner after a while. Cancelling it, or a newer banner, hides nothing. */
    suspend fun expireBanner(text: String) {
        delay(8.seconds)
        if (state.value.banner == text) hideBanner()
    }

    fun hideBanner() = mutableState.update { it.copy(banner = null) }

    // Private

    private fun show(step: DeletionState.Step) = mutableState.update { it.copy(step = step, isWorking = false, error = null) }

    private fun showError(text: String) = mutableState.update { it.copy(error = text, isWorking = false) }

    /** One call at a time. Its result is dropped when the flow closed or the account changed. */
    private suspend fun <T> work(body: suspend () -> T, onFailure: () -> Unit = {}, onSuccess: (T) -> Unit) {
        if (state.value.isWorking) return
        val started = generation
        mutableState.update { it.copy(isWorking = true, error = null) }
        val result = try {
            body()
        } catch (error: Exception) {
            rethrowCancellation(error)
            if (generation != started) return
            if (error is AuthGatewayException && error.reason == AuthGatewayException.Reason.SESSION_REJECTED) return onSessionRefused()
            onFailure()
            return showError(DeletionCopy.of(error))
        }
        if (generation == started) onSuccess(result)
    }

    private fun rethrowCancellation(error: Exception) {
        if (error is CancellationException) throw error
    }
}
