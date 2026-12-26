package com.yidhan.app.session

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.foundation.text.input.clearText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.autofill.ContentType
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import com.yidhan.core.session.RecoveryCopy
import com.yidhan.core.session.UnlockCopy

// Unlocking with a recovery key (`RecoveryScreens.swift`). What is typed here lives only in the
// fields: never in the activity's saved state, which Android can write to disk.

/** The recovery-key form, in place of the passphrase form. The key shows as typed, as on the web. */
@Composable
fun RecoveryKeyScreen(notice: String?, isWorking: Boolean, onSubmit: (recoveryKey: String) -> Unit, onUsePassphrase: () -> Unit) = SessionSheet {
    val recoveryKey = remember { TextFieldState() }
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { focus.requestFocus() }
    // The key is readable here, so it does not stay while the reader is in another app.
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) { recoveryKey.clearText() }
    val canSubmit = recoveryKey.text.isNotBlank() && !isWorking
    val submit = {
        if (canSubmit) {
            val typed = recoveryKey.text.toString()
            recoveryKey.clearText()
            onSubmit(typed)
        }
    }

    SessionTitle(UnlockCopy.TITLE, Modifier.padding(bottom = 8.dp))
    SessionBody(RecoveryCopy.BODY, Modifier.padding(bottom = 24.dp))
    SessionField(
        RecoveryCopy.FIELD_LABEL, recoveryKey, contentType = null, Modifier.focusRequester(focus),
        placeholder = RecoveryCopy.PLACEHOLDER, isRecoveryKey = true, onImeAction = submit,
    )
    Column(Modifier.padding(top = 16.dp)) {
        if (notice != null) SessionNotice(notice, Modifier.padding(bottom = 16.dp))
        val title = if (isWorking) RecoveryCopy.BUTTON_BUSY else RecoveryCopy.BUTTON
        SessionPrimaryButton(title, submit, Modifier.padding(bottom = 8.dp), isEnabled = canSubmit, isBusy = isWorking)
        SessionQuietButton(RecoveryCopy.USE_PASSPHRASE, onUsePassphrase, isEnabled = !isWorking)
    }
}

/** "Choose a new passphrase", after a recovery-key unlock. No note opens before it is saved. */
@Composable
fun NewPassphraseScreen(
    error: String?,
    isWorking: Boolean,
    onSave: (passphrase: CharArray, confirmation: CharArray) -> Unit,
    onCancel: () -> Unit,
) = SessionSheet {
    val passphrase = remember { TextFieldState() }
    val confirmation = remember { TextFieldState() }
    val passphraseFocus = remember { FocusRequester() }
    val confirmationFocus = remember { FocusRequester() }
    val focusManager = LocalFocusManager.current
    LaunchedEffect(Unit) { passphraseFocus.requestFocus() }
    val canSubmit = passphrase.text.isNotEmpty() && confirmation.text.isNotEmpty() && !isWorking
    val submit = {
        if (canSubmit) {
            // Puts the keyboard away: an error would show behind it.
            focusManager.clearFocus()
            onSave(passphrase.take(), confirmation.take())
        }
    }

    SessionTitle(RecoveryCopy.RESET_TITLE, Modifier.padding(bottom = 8.dp))
    SessionBody(RecoveryCopy.RESET_BODY, Modifier.padding(bottom = 24.dp))
    SessionField(
        RecoveryCopy.NEW_PASSPHRASE, passphrase, ContentType.NewPassword, Modifier.focusRequester(passphraseFocus),
        placeholder = RecoveryCopy.NEW_PASSPHRASE_PLACEHOLDER, isSecret = true, imeAction = ImeAction.Next,
    ) { confirmationFocus.requestFocus() }
    Column(Modifier.padding(top = 16.dp)) {
        SessionField(
            RecoveryCopy.CONFIRM, confirmation, ContentType.NewPassword,
            Modifier.focusRequester(confirmationFocus), isSecret = true, onImeAction = submit,
        )
    }
    Column(Modifier.padding(top = 16.dp)) {
        if (error != null) SessionNotice(error, Modifier.padding(bottom = 16.dp))
        val title = if (isWorking) RecoveryCopy.SAVE_BUSY else RecoveryCopy.SAVE
        SessionPrimaryButton(title, submit, Modifier.padding(bottom = 8.dp), isEnabled = canSubmit, isBusy = isWorking)
        SessionQuietButton(RecoveryCopy.CANCEL, onCancel, isEnabled = !isWorking)
    }
}
