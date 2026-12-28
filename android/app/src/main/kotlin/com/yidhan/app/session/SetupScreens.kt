package com.yidhan.app.session

import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.os.PersistableBundle
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.autofill.ContentType
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import com.yidhan.app.theme.Theme
import com.yidhan.core.session.SetupCopy
import com.yidhan.core.session.SetupFlow
import com.yidhan.core.session.SetupState
import com.yidhan.core.session.SignInCopy
import com.yidhan.core.vault.PassphrasePolicy
import com.yidhan.core.vault.PassphrasePolicy.Strength
import com.yidhan.core.vault.PassphraseSuggestion
import com.yidhan.core.vault.RecoveryKey
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.delay

// Setting up a new account (`SetupScreens.swift`). What is typed lives only in the fields, and
// the suggestion and the recovery key only in `SetupFlow`: none is in the activity's saved
// state, which Android can write to disk. They leave the app when the reader taps Copy or Share.

/** The step [setup] is on, or the update-required gate before setup starts. */
@Composable
fun SetupRoot(
    setup: SetupFlow,
    writesStarterNotes: Boolean,
    onSignOut: () -> Unit,
    clientOutdated: com.yidhan.core.sync.ClientVersionStatus.ClientOutdated? = null,
    isCheckingClientVersion: Boolean = false,
    onCheckClientVersion: () -> Unit = {},
) {
    if (clientOutdated != null) {
        SetupUpdateRequiredScreen(
            current = clientOutdated.clientVersion,
            minimum = clientOutdated.minVersion,
            isChecking = isCheckingClientVersion,
            onCheckAgain = onCheckClientVersion,
            onSignOut = onSignOut,
        )
        return
    }
    val state by setup.state.collectAsState()
    when (state.step) {
        SetupState.Step.PASSPHRASE -> {
            // On arrival, and after an auto-lock cleared the last one.
            LaunchedEffect(state.suggestion) { setup.showSuggestion() }
            SetupPassphraseScreen(
                state.suggestion, state.error, state.isWorking, onAnother = setup::newSuggestion, onUseSuggestion = { setup.useSuggestion() },
                onUseOwn = { passphrase, confirmation -> setup.usePassphrase(passphrase, confirmation) }, onSignOut,
            )
        }
        SetupState.Step.RECOVERY_KEY -> {
            val back = setup::backToPassphrase.takeIf { !state.writeSent }
            BackHandler(enabled = back != null) { back?.invoke() }
            SetupKeyScreen(state.recoveryKey.orEmpty(), onSaved = setup::confirmRecoveryKey, onBack = back)
        }
        SetupState.Step.CONFIRM_RECOVERY_KEY -> {
            BackHandler { setup.showRecoveryKeyAgain() }
            SetupConfirmKeyScreen(
                state.recoveryKey.orEmpty(), state.error, state.isWorking, onSave = { setup.save(it) },
                onShowAgain = setup::showRecoveryKeyAgain, onBack = setup::backToPassphrase.takeIf { !state.writeSent },
            )
        }
        SetupState.Step.DONE -> SetupDoneScreen(writesStarterNotes, onOpen = setup::open)
    }
}

/** Shown before first-time passphrase setup when this Android build is below `min_android_version`. */
@Composable
fun SetupUpdateRequiredScreen(
    current: Int,
    minimum: Int,
    isChecking: Boolean,
    onCheckAgain: () -> Unit,
    onSignOut: () -> Unit,
) = SessionSheet {
    SessionTitle(com.yidhan.core.sync.ClientVersionCopy.SETUP_TITLE, Modifier.padding(bottom = 8.dp))
    SessionBody(com.yidhan.core.sync.ClientVersionCopy.SETUP_BODY, Modifier.padding(bottom = 16.dp))
    SessionHint(com.yidhan.core.sync.ClientVersionCopy.versions(current, minimum), Modifier.padding(bottom = 24.dp))
    SessionPrimaryButton(
        title = if (isChecking) com.yidhan.core.sync.ClientVersionCopy.CHECKING else com.yidhan.core.sync.ClientVersionCopy.CHECK_AGAIN,
        onClick = onCheckAgain,
        isEnabled = !isChecking,
        isBusy = isChecking,
        modifier = Modifier.padding(bottom = 12.dp),
    )
    SessionQuietButton("Sign out", onSignOut)
}

/** Step 1: a passphrase made for the reader, or their own typed twice. */
@Composable
fun SetupPassphraseScreen(
    suggestion: String?,
    error: String?,
    isWorking: Boolean,
    onAnother: () -> Unit,
    onUseSuggestion: () -> Unit,
    onUseOwn: (passphrase: CharArray, confirmation: CharArray) -> Unit,
    onSignOut: () -> Unit,
    startsWithOwn: Boolean = false,
) = SessionSheet {
    var typesOwn by rememberSaveable { mutableStateOf(startsWithOwn) }
    val passphrase = remember { TextFieldState() }
    val confirmation = remember { TextFieldState() }
    // An auto-lock starts setup again on this same screen, and takes the suggestion away. What was
    // typed goes with it.
    LaunchedEffect(suggestion == null) {
        if (suggestion == null) {
            passphrase.forget()
            confirmation.forget()
        }
    }
    val focusManager = LocalFocusManager.current
    val isMatch = passphrase.text.contentEquals(confirmation.text)
    val canSubmit = !isWorking && if (typesOwn) isMatch && PassphrasePolicy.validate(passphrase.text) == null else suggestion != null
    val submit = {
        if (canSubmit) {
            focusManager.clearFocus()
            if (typesOwn) onUseOwn(passphrase.take(), confirmation.take()) else onUseSuggestion()
        }
    }

    SessionHint(SetupCopy.step(1), Modifier.padding(bottom = 8.dp))
    SessionTitle(SetupCopy.PASSPHRASE_TITLE, Modifier.padding(bottom = 8.dp))
    SessionBody(SetupCopy.PASSPHRASE_BODY, Modifier.padding(bottom = 24.dp))
    if (typesOwn) {
        OwnPassphrase(passphrase, confirmation, isMatch, submit)
        SessionQuietButton(SetupCopy.USE_SUGGESTION, {
            passphrase.forget()
            confirmation.forget()
            typesOwn = false
        }, isEnabled = !isWorking)
    } else {
        SessionHint(SetupCopy.SUGGESTION, Modifier.padding(bottom = 6.dp))
        SessionSecret(suggestion.orEmpty(), spoken = suggestion.orEmpty().replace(PassphraseSuggestion.SEPARATOR, " "))
        SessionHint(SetupCopy.SUGGESTION_NOTE, Modifier.padding(top = 6.dp, bottom = 12.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            CopyButton(suggestion, Modifier.weight(1f))
            SessionSecondaryButton(SetupCopy.ANOTHER, onAnother, Modifier.weight(1f), isEnabled = !isWorking)
        }
        SessionQuietButton(SetupCopy.TYPE_OWN, { typesOwn = true }, Modifier.padding(top = 4.dp), isEnabled = !isWorking)
    }
    SessionHint(SetupCopy.TAGS_NOTICE, Modifier.padding(top = 10.dp, bottom = 16.dp))
    if (error != null) SessionNotice(error, Modifier.padding(bottom = 16.dp))
    val title = if (isWorking) SetupCopy.PREPARING else SetupCopy.CONTINUE
    SessionPrimaryButton(title, submit, Modifier.padding(bottom = 8.dp), isEnabled = canSubmit, isBusy = isWorking)
    SessionQuietButton(SignInCopy.SIGN_OUT, onSignOut)
}

/** A new passphrase, typed twice, and how strong it is. */
@Composable
internal fun OwnPassphrase(
    passphrase: TextFieldState,
    confirmation: TextFieldState,
    isMatch: Boolean,
    onSubmit: () -> Unit,
    label: String = SetupCopy.PASSPHRASE,
    confirmLabel: String = SetupCopy.CONFIRM,
) {
    val confirmationFocus = remember { FocusRequester() }
    SessionField(
        label, passphrase, ContentType.NewPassword, placeholder = SetupCopy.PASSPHRASE_PLACEHOLDER,
        isSecret = true, imeAction = ImeAction.Next,
    ) { confirmationFocus.requestFocus() }
    PassphrasePolicy.strengthOf(passphrase.text)?.let { StrengthMeter(it, Modifier.padding(top = 8.dp)) }
    Column(Modifier.padding(top = 16.dp)) {
        SessionField(
            confirmLabel, confirmation, ContentType.NewPassword, Modifier.focusRequester(confirmationFocus),
            placeholder = SetupCopy.CONFIRM_PLACEHOLDER, isSecret = true, onImeAction = onSubmit,
        )
    }
    if (confirmation.text.isNotEmpty() && !isMatch) SessionHint(SetupCopy.NOT_MATCHING_YET, Modifier.padding(top = 6.dp))
}

/** "Strength: Good" and four bars, as on the web. */
@Composable
private fun StrengthMeter(strength: Strength, modifier: Modifier) = Column(modifier) {
    val colors = Theme.colors
    val bar = when (strength) {
        Strength.TOO_SHORT, Strength.WEAK -> colors.destructive
        Strength.FAIR -> colors.accent
        Strength.GOOD, Strength.STRONG -> colors.ctaBg
    }
    SessionHint(SetupCopy.strength(strength.label), color = if (strength == Strength.FAIR) colors.accentText else bar)
    Row(Modifier.padding(top = 6.dp), Arrangement.spacedBy(4.dp)) {
        for (index in 0 until 4) {
            Box(Modifier.weight(1f).height(4.dp).background(if (index < strength.score) bar else colors.glassBorder, CircleShape))
        }
    }
}

/** Step 2: the recovery key, shown this once. [onBack] is null once a save was sent. */
@Composable
fun SetupKeyScreen(recoveryKey: String, onSaved: () -> Unit, onBack: (() -> Unit)?) = SessionSheet {
    val context = LocalContext.current
    SessionHint(SetupCopy.step(2), Modifier.padding(bottom = 8.dp))
    SessionTitle(SetupCopy.KEY_TITLE, Modifier.padding(bottom = 8.dp))
    SessionBody(SetupCopy.KEY_BODY, Modifier.padding(bottom = 16.dp))
    SessionSecret(recoveryKey)
    Row(Modifier.padding(top = 12.dp, bottom = 16.dp), Arrangement.spacedBy(8.dp)) {
        CopyButton(recoveryKey, Modifier.weight(1f))
        SessionSecondaryButton(SetupCopy.SHARE, { context.shareSecret(SetupCopy.kit(recoveryKey)) }, Modifier.weight(1f))
    }
    SessionPrimaryButton(SetupCopy.SAVED, onSaved, Modifier.padding(bottom = 8.dp))
    if (onBack != null) SessionQuietButton(SetupCopy.BACK, onBack)
}

/** Step 2: the recovery key typed back. Saving sets the account up. */
@Composable
fun SetupConfirmKeyScreen(
    recoveryKey: String,
    error: String?,
    isWorking: Boolean,
    onSave: (typed: String) -> Unit,
    onShowAgain: () -> Unit,
    onBack: (() -> Unit)?,
) = SessionSheet {
    val typed = remember { TextFieldState() }
    val focus = remember { FocusRequester() }
    val focusManager = LocalFocusManager.current
    LaunchedEffect(Unit) { focus.requestFocus() }
    // The key is readable here, so it does not stay while the reader is in another app.
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) { typed.forget() }
    val isMatch = RecoveryKey.textsMatch(typed.text.toString(), recoveryKey)
    val submit = {
        if (isMatch && !isWorking) {
            val key = typed.text.toString()
            typed.forget()
            focusManager.clearFocus()
            onSave(key)
        }
    }

    SessionHint(SetupCopy.step(2), Modifier.padding(bottom = 8.dp))
    SessionTitle(SetupCopy.CONFIRM_KEY_TITLE, Modifier.padding(bottom = 8.dp))
    SessionBody(SetupCopy.CONFIRM_KEY_BODY, Modifier.padding(bottom = 24.dp))
    SessionField(SetupCopy.KEY, typed, contentType = null, Modifier.focusRequester(focus), isRecoveryKey = true, onImeAction = submit)
    if (typed.text.isNotEmpty() && !isMatch) SessionHint(SetupCopy.KEY_NOT_MATCHING_YET, Modifier.padding(top = 6.dp))
    Column(Modifier.padding(top = 16.dp)) {
        if (error != null) SessionNotice(error, Modifier.padding(bottom = 16.dp))
        val title = if (isWorking) SetupCopy.SAVING_KEY else SetupCopy.SAVE_KEY
        SessionPrimaryButton(title, submit, Modifier.padding(bottom = 8.dp), isEnabled = isMatch && !isWorking, isBusy = isWorking)
        SessionQuietButton(SetupCopy.SHOW_AGAIN, onShowAgain, isEnabled = !isWorking)
        if (onBack != null) SessionQuietButton(SetupCopy.BACK, onBack, isEnabled = !isWorking)
    }
}

/** Step 3. */
@Composable
fun SetupDoneScreen(writesStarterNotes: Boolean, onOpen: () -> Unit) = SessionSheet {
    SessionHint(SetupCopy.step(3), Modifier.padding(bottom = 8.dp))
    SessionTitle(SetupCopy.DONE_TITLE, Modifier.padding(bottom = 8.dp))
    SessionBody(SetupCopy.doneBody(writesStarterNotes), Modifier.padding(bottom = 24.dp))
    SessionPrimaryButton(SetupCopy.OPEN, onOpen)
}

/** Copy, which says "Copied" for two seconds. [isMain] fills it. */
@Composable
internal fun CopyButton(secret: String?, modifier: Modifier, isMain: Boolean = false) {
    val context = LocalContext.current
    var isCopied by remember(secret) { mutableStateOf(false) }
    if (isCopied) LaunchedEffect(Unit) {
        delay(2.seconds)
        isCopied = false
    }
    val title = if (isCopied) SetupCopy.COPIED else SetupCopy.COPY
    val copy = {
        if (secret != null) {
            context.copySecret(secret)
            isCopied = true
        }
    }
    if (isMain) SessionPrimaryButton(title, copy, modifier, isEnabled = secret != null)
    else SessionSecondaryButton(title, copy, modifier, isEnabled = secret != null)
}

/** Marked as a secret, so Android's clipboard preview hides it. Android 13 and later clear the clipboard after a while. */
private fun Context.copySecret(secret: String) {
    val clip = ClipData.newPlainText("Yidhan", secret)
    // The value of ClipDescription.EXTRA_IS_SENSITIVE, which older phones do not define and some of their keyboards read.
    clip.description.extras = PersistableBundle().apply { putBoolean("android.content.extra.IS_SENSITIVE", true) }
    getSystemService(ClipboardManager::class.java).setPrimaryClip(clip)
}

/**
 * To the app the reader picks: a password manager, a printer, a chat.
 *
 * The share sheet shows the text, and its window is not a secure one. In a task of its own it is not in
 * the recent apps, and it ends when the reader goes elsewhere (Android's `ResolverActivity.onStop`). In
 * this app's task, a picture of it would stand there for the app.
 */
internal fun Context.shareSecret(text: String) {
    val send = Intent(Intent.ACTION_SEND).setType(ClipDescription.MIMETYPE_TEXT_PLAIN).putExtra(Intent.EXTRA_TEXT, text)
    startActivity(Intent.createChooser(send, null).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
}
