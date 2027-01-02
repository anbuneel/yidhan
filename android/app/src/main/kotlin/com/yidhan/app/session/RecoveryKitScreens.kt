package com.yidhan.app.session

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import com.yidhan.app.library.TextButton
import com.yidhan.app.library.sans
import com.yidhan.app.settings.SettingsAction
import com.yidhan.app.settings.SettingsHint
import com.yidhan.app.settings.SettingsSection
import com.yidhan.app.theme.Theme
import com.yidhan.core.session.RecoveryKeyState
import com.yidhan.core.session.RecoveryKitCopy
import com.yidhan.core.session.RecoveryKitFlow
import com.yidhan.core.session.RecoveryKitState

// A recovery key for an open vault (`RecoveryKitScreens.swift`): its screen, its row in settings and
// the library's line. The key comes from `RecoveryKitFlow`, which clears it on every way out. The
// steps that show it and check it are setup's (`SetupScreens.kt`).

/** What settings and the library need to offer a recovery key. */
class RecoveryControls(
    val state: RecoveryKeyState,
    val isOutdated: Boolean,
    /** A key was saved from settings, which are still open. */
    val wasSaved: Boolean,
    val onMake: (fromSettings: Boolean) -> Unit,
    /** Settings opened: asks the server again. */
    val onRefresh: () -> Unit,
    val onSettingsClosed: () -> Unit,
)

/** The step [kit] is on, in place of the library. */
@Composable
fun RecoveryKitRoot(kit: RecoveryKitFlow, state: RecoveryKitState) {
    // While a save runs nothing closes it: its key may be the one that works from here on.
    BackHandler { if (state.step == RecoveryKitState.Step.CONFIRM) kit.showAgain() else kit.close() }
    RecoveryKitScreen(
        state, onTryAgain = { kit.tryAgain() }, onSaved = kit::keySaved, onSave = { kit.save(it) }, onShowAgain = kit::showAgain, onCancel = kit::close,
    )
}

@Composable
fun RecoveryKitScreen(
    state: RecoveryKitState,
    onTryAgain: () -> Unit,
    onSaved: () -> Unit,
    onSave: (typed: String) -> Unit,
    onShowAgain: () -> Unit,
    onCancel: () -> Unit,
) {
    val hint = RecoveryKitCopy.REPLACES.takeIf { state.replacesKey }
    when (val step = state.step) {
        null -> Unit
        RecoveryKitState.Step.PREPARING, RecoveryKitState.Step.FAILED -> SessionSheet {
            SessionTitle(RecoveryKitCopy.TITLE, Modifier.padding(bottom = 8.dp))
            if (step == RecoveryKitState.Step.PREPARING) SessionBody(RecoveryKitCopy.PREPARING, Modifier.padding(bottom = 24.dp))
            state.error?.let { SessionNotice(it, Modifier.padding(top = 8.dp, bottom = 16.dp)) }
            if (state.canTryAgain) SessionPrimaryButton(RecoveryKitCopy.TRY_AGAIN, onTryAgain, Modifier.padding(bottom = 8.dp))
            SessionQuietButton(RecoveryKitCopy.CANCEL, onCancel)
        }
        RecoveryKitState.Step.SHOW -> SetupKeyScreen(state.recoveryKey.orEmpty(), onSaved, onCancel, hint, RecoveryKitCopy.CANCEL)
        RecoveryKitState.Step.CONFIRM, RecoveryKitState.Step.SAVING -> SetupConfirmKeyScreen(
            state.recoveryKey.orEmpty(), state.error, isWorking = step == RecoveryKitState.Step.SAVING, onSave, onShowAgain, onCancel, hint, RecoveryKitCopy.CANCEL,
        )
    }
}

/** "Recovery key" in settings: whether there is one, and the way to make one. */
@Composable
internal fun RecoveryKeySection(recovery: RecoveryControls) = SettingsSection(RecoveryKitCopy.SETTINGS_TITLE) {
    RecoveryKitCopy.action(recovery.state, recovery.isOutdated)?.let { SettingsAction(it, { recovery.onMake(true) }) }
    SettingsHint(RecoveryKitCopy.status(recovery.state, recovery.isOutdated, recovery.wasSaved))
}

/** The library's line for an account with no recovery key. */
@Composable
internal fun RecoveryReminderLine(onMake: () -> Unit, onNotNow: () -> Unit) {
    // It does not scroll, so at the largest text sizes it must leave room for the notes.
    val density = LocalDensity.current
    CompositionLocalProvider(LocalDensity provides Density(density.density, density.fontScale.coerceAtMost(MAX_REMINDER_SCALE))) { Column(Modifier.fillMaxWidth().background(Theme.colors.bgSecondary).padding(start = 16.dp, top = 12.dp, end = 16.dp)) {
        BasicText(RecoveryKitCopy.REMINDER, style = sans(14, 20, Theme.colors.textSecondary))
        FlowRow(Modifier.offset(x = (-12).dp), Arrangement.spacedBy(8.dp)) {
            TextButton(RecoveryKitCopy.MAKE, onMake)
            TextButton(RecoveryKitCopy.NOT_NOW, onNotNow)
        }
    } }
}

private const val MAX_REMINDER_SCALE = 1.3f
