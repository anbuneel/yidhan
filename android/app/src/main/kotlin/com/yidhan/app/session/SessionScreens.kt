package com.yidhan.app.session

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.foundation.text.input.rememberTextFieldState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.autofill.ContentType
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import com.yidhan.app.LogoMark
import com.yidhan.app.biometric.BiometricButton
import com.yidhan.core.session.BiometricOffer
import com.yidhan.core.session.OAuthProvider
import com.yidhan.core.session.SignInCopy
import com.yidhan.core.session.SignOutCopy
import com.yidhan.core.session.UnlockCopy
import com.yidhan.core.session.UnsentWork

// The sign-in and unlock screens. Each takes plain values and functions, so the debug gallery
// can show any state without a server. `SessionRoot` binds them to the session.

/** No Supabase project in this build. Only a developer sees this. */
@Composable
fun NotConfiguredScreen() = SessionSheet {
    SessionTitle("Not configured", Modifier.padding(bottom = 8.dp))
    SessionBody("This build has no Supabase project, so it cannot sign in. The steps are in docs/setup/android-build.md, under \"The Supabase project\".")
}

/** Google and GitHub first, then email and password, as on the web. */
@Composable
fun SignInScreen(
    error: String?,
    isWorking: Boolean,
    /** The provider whose browser sign-in is running, if that is the work. */
    oauthProvider: OAuthProvider?,
    onSignIn: (email: String, password: String) -> Unit,
    onProvider: (OAuthProvider) -> Unit,
) = SessionSheet {
    val email = rememberTextFieldState()
    // Not rememberTextFieldState, which writes the text into the activity's saved state.
    val password = remember { TextFieldState() }
    val passwordFocus = remember { FocusRequester() }
    val canSubmit = email.text.isNotBlank() && password.text.isNotEmpty() && !isWorking
    val submit = { if (canSubmit) onSignIn(email.text.toString(), password.text.toString()) }

    LogoMark(Modifier.padding(bottom = 16.dp).size(44.dp))
    SessionTitle(SignInCopy.TITLE, Modifier.padding(bottom = 24.dp))
    OAuthButtons(oauthProvider, isEnabled = !isWorking, onProvider, Modifier.padding(bottom = 20.dp))
    OrContinueWithEmail(Modifier.padding(bottom = 20.dp))
    SessionField(SignInCopy.EMAIL, email, ContentType.Username, imeAction = ImeAction.Next) { passwordFocus.requestFocus() }
    Column(Modifier.padding(top = 16.dp, bottom = 20.dp)) {
        SessionField(SignInCopy.PASSWORD, password, ContentType.Password, Modifier.focusRequester(passwordFocus), isSecret = true, onImeAction = submit)
    }
    if (error != null) SessionNotice(error, Modifier.padding(bottom = 16.dp))
    val isSigningIn = isWorking && oauthProvider == null
    SessionPrimaryButton(if (isSigningIn) SignInCopy.BUTTON_BUSY else SignInCopy.BUTTON, submit, isEnabled = canSubmit, isBusy = isSigningIn)
}

/** "Unlock your notes", with a passphrase, or a fingerprint when [biometrics] offers one. */
@Composable
fun UnlockScreen(
    notice: String?,
    lockoutSeconds: Int?,
    isWorking: Boolean,
    hasRecoveryKey: Boolean,
    onUnlock: (passphrase: CharArray) -> Unit,
    onUseRecoveryKey: () -> Unit,
    onSignOut: () -> Unit,
    biometrics: BiometricOffer? = null,
    onBiometrics: () -> Unit = {},
) = SessionSheet {
    // Never in the activity's saved state, which Android can write to disk.
    val passphrase = remember { TextFieldState() }
    val focus = remember { FocusRequester() }
    // Not while the prompt is due or open: the keyboard would come up behind it.
    val takesFocus = biometrics == null || !(biometrics.startsItself || isWorking)
    LaunchedEffect(takesFocus) { if (takesFocus) focus.requestFocus() }
    val canSubmit = passphrase.text.isNotEmpty() && lockoutSeconds == null && !isWorking
    // The field is empty before the unlock starts, so the text is not on screen while it runs.
    val submit = { if (canSubmit) onUnlock(passphrase.take()) }

    SessionTitle(UnlockCopy.TITLE, Modifier.padding(bottom = 8.dp))
    SessionBody(if (hasRecoveryKey) UnlockCopy.BODY_WITH_RECOVERY_KEY else UnlockCopy.BODY, Modifier.padding(bottom = 24.dp))
    SessionField(
        UnlockCopy.FIELD_LABEL, passphrase, ContentType.Password, Modifier.focusRequester(focus),
        placeholder = UnlockCopy.PLACEHOLDER, isSecret = true, onImeAction = submit,
    )
    Column(Modifier.padding(top = 16.dp)) {
        if (notice != null) SessionNotice(notice, Modifier.padding(bottom = 16.dp))
        val title = when {
            isWorking -> UnlockCopy.BUTTON_BUSY
            lockoutSeconds != null -> UnlockCopy.lockedButton(lockoutSeconds)
            else -> UnlockCopy.BUTTON
        }
        SessionPrimaryButton(title, submit, Modifier.padding(bottom = 8.dp), isEnabled = canSubmit, isBusy = isWorking)
        if (biometrics != null) BiometricButton(biometrics.kind, onBiometrics, Modifier.padding(bottom = 8.dp), isEnabled = !isWorking)
        SessionQuietButton(UnlockCopy.USE_RECOVERY_KEY, onUseRecoveryKey, isEnabled = !isWorking)
        SessionQuietButton(SignInCopy.SIGN_OUT, onSignOut)
    }
}

/** The account has a vault and no passphrase of its own, which this app cannot set up. */
/** Before a sign-out that would lose something. Back, and a tap beside it, cancel. */
@Composable
internal fun SignOutQuestion(work: UnsentWork, onSignOut: () -> Unit, onCancel: () -> Unit) =
    Dialog(onCancel) { SignOutQuestionCard(work, onSignOut, onCancel) }

@Composable
internal fun SignOutQuestionCard(work: UnsentWork, onSignOut: () -> Unit, onCancel: () -> Unit) =
    UnsentQuestionCard(SignOutCopy.TITLE, SignOutCopy.body(work), SignOutCopy.ANYWAY, onSignOut, onCancel)

@Composable
internal fun UnsentQuestionCard(title: String, body: String, anyway: String, onAnyway: () -> Unit, onCancel: () -> Unit) = SessionCard(title, body) {
    // Cancel is the filled one: it loses nothing.
    SessionPrimaryButton(SignOutCopy.CANCEL, onCancel, Modifier.padding(bottom = 8.dp))
    SessionQuietButton(anyway, onAnyway)
}

@Composable
fun NeedsWebSetupScreen(onSignOut: () -> Unit) = SessionSheet {
    SessionTitle(UnlockCopy.NOT_SET_UP_TITLE, Modifier.padding(bottom = 8.dp))
    SessionBody(UnlockCopy.NOT_SET_UP_BODY, Modifier.padding(bottom = 24.dp))
    SessionQuietButton(SignInCopy.SIGN_OUT, onSignOut)
}
