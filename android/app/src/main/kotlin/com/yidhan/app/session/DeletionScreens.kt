package com.yidhan.app.session

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.autofill.ContentType
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import com.yidhan.core.session.DeletionCopy
import com.yidhan.core.session.DeletionFlow
import com.yidhan.core.session.DeletionIdentity
import com.yidhan.core.session.DeletionState
import com.yidhan.core.session.UnsentWork
import java.time.Instant

// Account deletion (`DeletionViews.swift`), after the web's `LettingGoModal.tsx`,
// `ReAuthModal.tsx` and `WelcomeBackPrompt.tsx`.

/** Shows the step [deletion] is on in place of [content], and its banner above either. */
@Composable
fun DeletionCover(deletion: DeletionFlow, content: @Composable () -> Unit) {
    val state by deletion.state.collectAsState()
    Box(Modifier.fillMaxSize()) {
        when (val step = state.step) {
            null -> content()
            is DeletionState.Step.WelcomeBack -> WelcomeBackScreen(
                step.request.daysRemaining(Instant.now()), state.error, state.isWorking,
                onStay = { deletion.stay() }, onContinue = deletion::continueLettingGo,
            )
            else -> {
                BackHandler(onBack = deletion::cancel)
                when (step) {
                    is DeletionState.Step.Explain -> LettingGoScreen(DeletionCopy.date(step.releaseAt), onLetGo = { deletion.letGo() }, onCancel = deletion::cancel)
                    is DeletionState.Step.AskUnsent -> {
                        val date = DeletionCopy.date(step.explain.releaseAt)
                        LettingGoScreen(date, onLetGo = {}, onCancel = deletion::cancel)
                        // Back, and a tap beside it, cancel. That ends the whole flow, so the changes can sync first.
                        Dialog(deletion::cancel) { LetGoQuestionCard(step.work, date, onLetGo = deletion::letGoAnyway, onCancel = deletion::cancel) }
                    }
                    is DeletionState.Step.Confirm -> ReauthScreen(
                        step.identity, step.codeSent, state.error, state.isWorking,
                        onSendCode = { deletion.sendCode() }, onConfirm = { deletion.confirm(it) }, onCancel = deletion::cancel,
                    )
                    else -> LettingGoOpeningScreen(state.error, onRetry = { deletion.begin() }, onCancel = deletion::cancel)
                }
            }
        }
        state.banner?.let { text ->
            LaunchedEffect(text) { deletion.expireBanner(text) }
            SessionBanner(text, deletion::hideBanner, Modifier.align(Alignment.TopCenter))
        }
    }
}

/** "Letting go", before the account's status is known. */
@Composable
fun LettingGoOpeningScreen(error: String?, onRetry: () -> Unit, onCancel: () -> Unit) = SessionSheet {
    SessionTitle(DeletionCopy.TITLE, Modifier.padding(bottom = 16.dp))
    if (error == null) {
        SessionBody(DeletionCopy.CHECKING, Modifier.padding(bottom = 24.dp))
    } else {
        SessionNotice(error, Modifier.padding(bottom = 16.dp))
        SessionPrimaryButton(DeletionCopy.RETRY, onRetry, Modifier.padding(bottom = 8.dp))
    }
    SessionQuietButton(DeletionCopy.CANCEL, onCancel)
}

/** "Letting go": when, and what it means. */
@Composable
fun LettingGoScreen(date: String, onLetGo: () -> Unit, onCancel: () -> Unit) = SessionSheet {
    SessionTitle(DeletionCopy.TITLE, Modifier.padding(bottom = 16.dp))
    SessionBody(DeletionCopy.willBeDeleted(date), Modifier.padding(bottom = 8.dp), isStrong = true)
    SessionBody(DeletionCopy.EXPLANATION, Modifier.padding(bottom = 20.dp))
    SessionBody(DeletionCopy.KEEPSAKES_TITLE, isStrong = true)
    SessionHint(DeletionCopy.KEEPSAKES_BODY, Modifier.padding(top = 4.dp, bottom = 24.dp))
    SessionPrimaryButton(DeletionCopy.LET_GO, onLetGo, Modifier.padding(bottom = 8.dp), isDestructive = true)
    SessionQuietButton(DeletionCopy.CANCEL, onCancel)
}

/** Before a deletion request that would lose something. */
@Composable
internal fun LetGoQuestionCard(work: UnsentWork, date: String, onLetGo: () -> Unit, onCancel: () -> Unit) =
    UnsentQuestionCard(DeletionCopy.UNSENT_TITLE, DeletionCopy.unsentBody(work, date), DeletionCopy.LET_GO_ANYWAY, onLetGo, onCancel)

/** "Confirm it's you": the password, or Send code and then the code. */
@Composable
fun ReauthScreen(
    identity: DeletionIdentity,
    codeSent: Boolean,
    error: String?,
    isWorking: Boolean,
    onSendCode: () -> Unit,
    onConfirm: (secret: String) -> Unit,
    onCancel: () -> Unit,
) = SessionSheet {
    val secret = remember { TextFieldState() }
    val focusManager = LocalFocusManager.current
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) { secret.forget() }
    val submit = {
        if (!isWorking) {
            val typed = secret.text.toString()
            secret.forget()
            focusManager.clearFocus()
            onConfirm(typed)
        }
    }

    SessionTitle(DeletionCopy.REAUTH_TITLE, Modifier.padding(bottom = 8.dp))
    SessionBody(DeletionCopy.REAUTH_BODY, Modifier.padding(bottom = 12.dp))
    identity.codeProvider?.let { SessionBody(DeletionCopy.codeBody(it, identity.email), Modifier.padding(bottom = 12.dp)) }
    val asksForSecret = !identity.usesCode || codeSent
    if (asksForSecret) Column(Modifier.padding(top = 12.dp, bottom = 16.dp)) {
        val focus = remember { FocusRequester() }
        LaunchedEffect(Unit) { focus.requestFocus() }
        if (identity.usesCode) {
            SessionField(
                DeletionCopy.CODE, secret, contentType = null, Modifier.focusRequester(focus),
                placeholder = DeletionCopy.CODE_PLACEHOLDER, keyboard = KeyboardType.Number, onImeAction = submit,
            )
        } else {
            SessionField(
                DeletionCopy.PASSWORD, secret, ContentType.Password, Modifier.focusRequester(focus),
                placeholder = DeletionCopy.PASSWORD_PLACEHOLDER, isSecret = true, onImeAction = submit,
            )
        }
    }
    if (error != null) SessionNotice(error, Modifier.padding(bottom = 16.dp))
    val title = if (isWorking) DeletionCopy.VERIFYING else if (asksForSecret) DeletionCopy.CONFIRM else DeletionCopy.SEND_CODE
    SessionPrimaryButton(title, if (asksForSecret) submit else onSendCode, Modifier.padding(bottom = 8.dp), isEnabled = !isWorking, isBusy = isWorking)
    SessionQuietButton(DeletionCopy.CANCEL, onCancel, isEnabled = !isWorking)
}

/** "Welcome back", when a request is waiting. */
@Composable
fun WelcomeBackScreen(daysRemaining: Int, error: String?, isWorking: Boolean, onStay: () -> Unit, onContinue: () -> Unit) = SessionSheet {
    SessionTitle(DeletionCopy.WELCOME_BACK_TITLE, Modifier.padding(bottom = 20.dp))
    SessionBody(DeletionCopy.SET_TO_BE_DELETED, Modifier.padding(bottom = 6.dp), isStrong = true)
    SessionBody(DeletionCopy.deletedIn(daysRemaining), Modifier.padding(bottom = 28.dp))
    if (error != null) SessionNotice(error, Modifier.padding(bottom = 16.dp))
    val title = if (isWorking) DeletionCopy.STAYING else DeletionCopy.STAY
    SessionPrimaryButton(title, onStay, Modifier.padding(bottom = 8.dp), isEnabled = !isWorking, isBusy = isWorking)
    SessionQuietButton(DeletionCopy.CONTINUE_LETTING_GO, onContinue, isEnabled = !isWorking)
}
