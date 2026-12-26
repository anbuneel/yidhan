package com.yidhan.app.backup

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import com.yidhan.app.library.sans
import com.yidhan.app.session.OwnPassphrase
import com.yidhan.app.session.SessionBody
import com.yidhan.app.session.SessionCard
import com.yidhan.app.session.SessionField
import com.yidhan.app.session.SessionHint
import com.yidhan.app.session.SessionNotice
import com.yidhan.app.session.SessionPrimaryButton
import com.yidhan.app.session.SessionQuietButton
import com.yidhan.app.session.forget
import com.yidhan.app.session.take
import com.yidhan.app.settings.ExportStatus
import com.yidhan.app.settings.SettingsAction
import com.yidhan.app.settings.SettingsHint
import com.yidhan.app.theme.Theme
import com.yidhan.core.backup.BackupCopy
import com.yidhan.core.export.ExportCopy
import com.yidhan.core.export.ExportFile
import com.yidhan.core.export.ExportFormat
import com.yidhan.core.export.ExportState
import com.yidhan.core.vault.PassphrasePolicy

/** The restore, for the screen of an account that may do one. */
class RestoreControls(
    val state: RestoreState,
    /** Opens the file screen. */
    val onPick: () -> Unit,
    /** Empties the passphrase. */
    val onOpen: (CharArray) -> Unit,
    val onConfirm: () -> Unit,
    val onCancel: () -> Unit,
)

/** "Encrypted backup" in settings (`BackupSection` in `BackupViews.swift`): make one, and restore one. */
@Composable
internal fun BackupRows(
    export: ExportState,
    onBackUp: (CharArray) -> Unit,
    onSaveFile: (ExportFile) -> Unit,
    onStop: () -> Unit,
    restore: RestoreControls?,
) {
    var isAsking by rememberSaveable { mutableStateOf(false) }
    if (export.format == ExportFormat.ENCRYPTED_BACKUP) {
        // Trying again starts with the passphrase: nothing has kept it.
        ExportStatus(export, onExport = { isAsking = true }, onSaveFile, onStop)
    } else {
        SettingsAction(ExportCopy.action(ExportFormat.ENCRYPTED_BACKUP), { isAsking = true })
    }
    if (restore != null) SettingsAction(BackupCopy.RESTORE, restore.onPick)
    SettingsHint(if (restore == null) BackupCopy.HINT else BackupCopy.HINT_WITH_RESTORE)
    if (isAsking) Dialog({ isAsking = false }) {
        BackupPassphraseCard(onMake = {
            isAsking = false
            onBackUp(it)
        }, onCancel = { isAsking = false })
    }
    if (restore != null && restore.state != RestoreState.Idle) {
        // Once it writes there is nothing to go back from.
        Dialog({ if (restore.state !is RestoreState.Restoring) restore.onCancel() }) { RestoreCard(restore) }
    }
}

/** The passphrase of a new backup, typed twice. */
@Composable
internal fun BackupPassphraseCard(onMake: (CharArray) -> Unit, onCancel: () -> Unit) = SessionCard(BackupCopy.CREATE_TITLE, BackupCopy.CREATE_BODY) {
    val passphrase = remember { TextFieldState() }
    val confirmation = remember { TextFieldState() }
    fun forget() {
        passphrase.forget()
        confirmation.forget()
    }
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) { forget() }
    val isMatch = passphrase.text.contentEquals(confirmation.text)
    val canMake = isMatch && PassphrasePolicy.validate(passphrase.text) == null
    val make = {
        if (canMake) {
            confirmation.forget()
            onMake(passphrase.take())
        }
    }
    OwnPassphrase(passphrase, confirmation, isMatch, make, BackupCopy.PASSPHRASE, BackupCopy.CONFIRM)
    SessionPrimaryButton(BackupCopy.CREATE, make, Modifier.padding(top = 20.dp, bottom = 8.dp), isEnabled = canMake)
    SessionQuietButton(BackupCopy.CANCEL, {
        forget()
        onCancel()
    })
}

/** One step of a restore (`RestoreSheet` in `BackupViews.swift`). */
@Composable
internal fun RestoreCard(restore: RestoreControls) {
    when (val state = restore.state) {
        RestoreState.Idle -> Unit
        RestoreState.Reading -> SessionCard(BackupCopy.RESTORE, BackupCopy.READING) { SessionQuietButton(BackupCopy.CANCEL, restore.onCancel) }
        // One card for both, so the field and the keyboard stay when a passphrase is wrong.
        is RestoreState.NeedsPassphrase, is RestoreState.Opening -> OpenCard(state, restore)
        is RestoreState.Review -> ReviewCard(state.summary, isWorking = false, restore)
        is RestoreState.Restoring -> ReviewCard(state.summary, isWorking = true, restore)
        is RestoreState.Done -> SessionCard(BackupCopy.RESTORE, body = null) {
            Column(Modifier.padding(bottom = 12.dp).semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite }) {
                for (line in BackupCopy.done(state.result.notes, state.result.alreadyHere)) SessionBody(line, Modifier.padding(bottom = 8.dp))
            }
            SessionPrimaryButton(BackupCopy.DONE, restore.onCancel)
        }
        is RestoreState.Failed -> SessionCard(BackupCopy.RESTORE, body = null) {
            SessionNotice(state.reason, Modifier.padding(bottom = 20.dp))
            SessionPrimaryButton(BackupCopy.DONE, restore.onCancel)
        }
    }
}

@Composable
private fun FileName(name: String) =
    BasicText(name, Modifier.padding(bottom = 16.dp), style = sans(14, 20, Theme.colors.textSecondary), maxLines = 2, overflow = TextOverflow.Ellipsis)

@Composable
private fun OpenCard(state: RestoreState, restore: RestoreControls) = SessionCard(BackupCopy.OPEN_TITLE, BackupCopy.OPEN_BODY) {
    val isWorking = state is RestoreState.Opening
    val asks = state as? RestoreState.NeedsPassphrase
    val passphrase = remember { TextFieldState() }
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { focus.requestFocus() }
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) { passphrase.forget() }
    val open = { if (!isWorking) restore.onOpen(passphrase.take()) }
    FileName(asks?.fileName ?: (state as? RestoreState.Opening)?.fileName.orEmpty())
    // No content type: a password manager would offer the account's passphrase, or keep this one in its place.
    SessionField(BackupCopy.PASSPHRASE, passphrase, contentType = null, Modifier.focusRequester(focus), isSecret = true, onImeAction = open)
    asks?.error?.let { SessionNotice(it, Modifier.padding(top = 12.dp)) }
    SessionPrimaryButton(if (isWorking) BackupCopy.OPENING else BackupCopy.OPEN, open, Modifier.padding(top = 20.dp, bottom = 8.dp), isBusy = isWorking)
    SessionQuietButton(BackupCopy.CANCEL, {
        passphrase.forget()
        restore.onCancel()
    })
}

@Composable
private fun ReviewCard(summary: BackupSummary, isWorking: Boolean, restore: RestoreControls) = SessionCard(BackupCopy.RESTORE, body = null) {
    FileName(summary.fileName)
    SessionBody(BackupCopy.contents(summary.notes, summary.tags), Modifier.padding(bottom = 8.dp), isStrong = true)
    if (summary.createdAt != null) SessionHint(BackupCopy.made(summary.createdAt), Modifier.padding(bottom = 8.dp))
    if (summary.newTags > 0) SessionHint(BackupCopy.newTags(summary.newTags), Modifier.padding(bottom = 8.dp))
    SessionBody(BackupCopy.ADDS, Modifier.padding(bottom = 20.dp))
    SessionPrimaryButton(if (isWorking) BackupCopy.RESTORING else BackupCopy.CONFIRM_RESTORE, restore.onConfirm, Modifier.padding(bottom = 8.dp), isBusy = isWorking)
    if (!isWorking) SessionQuietButton(BackupCopy.CANCEL, restore.onCancel)
}
