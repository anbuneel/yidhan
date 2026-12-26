package com.yidhan.app.biometric

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import com.yidhan.app.session.SessionBody
import com.yidhan.app.session.SessionPrimaryButton
import com.yidhan.app.session.SessionQuietButton
import com.yidhan.app.session.SessionTitle
import com.yidhan.app.session.sans
import com.yidhan.app.theme.Theme
import com.yidhan.core.biometric.BiometricCopy
import com.yidhan.core.biometric.BiometricKind
import com.yidhan.core.session.AppSession
import com.yidhan.core.session.BiometricSetting

/** Lets the prompt open by itself, on the unlock screen, while the app is in front. */
@Composable
internal fun StartBiometricsIfDue(session: AppSession) {
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    LaunchedEffect(session, lifecycle) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) { session.state.collect { session.startBiometricsIfDue() } }
    }
}

/** Outlined, so the passphrase form's button stays the one filled button on the screen. */
@Composable
internal fun BiometricButton(kind: BiometricKind, onClick: () -> Unit, modifier: Modifier = Modifier, isEnabled: Boolean = true) {
    val corner = RoundedCornerShape(8.dp)
    Box(
        modifier.fillMaxWidth().clip(corner).border(1.dp, Theme.colors.inputBorder, corner)
            .clickable(enabled = isEnabled, role = Role.Button, onClick = onClick)
            .heightIn(min = 48.dp).padding(horizontal = 16.dp, vertical = 11.dp),
        contentAlignment = Alignment.Center,
    ) {
        val color = if (isEnabled) Theme.colors.accentText else Theme.colors.textTertiary
        BasicText(BiometricCopy.unlockButton(kind), style = sans(17, 22, color, semibold = true, align = TextAlign.Center))
    }
}

/** Over the open app: "Use your fingerprint next time?", or why turning it on failed. */
@Composable
internal fun BiometricQuestion(setting: BiometricSetting, onTurnOn: () -> Unit, onNotNow: () -> Unit, onDismissNote: () -> Unit) {
    val note = setting.note
    when {
        // A tap beside it is not an answer. Back is "Not now".
        setting.isAsking -> Dialog(onNotNow, DialogProperties(dismissOnClickOutside = false)) { BiometricQuestionCard(setting.kind, onTurnOn, onNotNow) }
        note != null -> Dialog(onDismissNote) { BiometricNoteCard(note, onDismissNote) }
    }
}

@Composable
internal fun BiometricQuestionCard(kind: BiometricKind, onTurnOn: () -> Unit, onNotNow: () -> Unit) =
    Card(BiometricCopy.askTitle(kind), BiometricCopy.askBody(kind)) {
        SessionPrimaryButton(BiometricCopy.TURN_ON, onTurnOn, Modifier.padding(bottom = 8.dp))
        SessionQuietButton(BiometricCopy.NOT_NOW, onNotNow)
    }

@Composable
internal fun BiometricNoteCard(note: String, onDismiss: () -> Unit) =
    Card(BiometricCopy.NOT_TURNED_ON, note) { SessionPrimaryButton(BiometricCopy.OK, onDismiss) }

@Composable
private fun Card(title: String, body: String, buttons: @Composable () -> Unit) {
    val shape = RoundedCornerShape(12.dp)
    Column(
        Modifier.widthIn(max = 400.dp).clip(shape).background(Theme.colors.bgPrimary).border(1.dp, Theme.colors.glassBorder, shape)
            .verticalScroll(rememberScrollState()).padding(24.dp),
    ) {
        SessionTitle(title, Modifier.padding(bottom = 8.dp))
        SessionBody(body, Modifier.padding(bottom = 24.dp))
        buttons()
    }
}
