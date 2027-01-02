package com.yidhan.app.settings

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.dp
import com.yidhan.app.BuildConfig
import com.yidhan.app.R
import com.yidhan.app.backup.BackupRestorer
import com.yidhan.app.backup.BackupRows
import com.yidhan.app.backup.RestoreControls
import com.yidhan.app.library.IconButton
import com.yidhan.app.library.TopBar
import com.yidhan.app.library.sans
import com.yidhan.app.library.serif
import com.yidhan.app.session.RecoveryControls
import com.yidhan.app.session.RecoveryKeySection
import com.yidhan.app.session.SessionNotice
import com.yidhan.app.theme.Theme
import com.yidhan.core.backup.BackupCopy
import com.yidhan.core.biometric.BiometricCopy
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.export.ExportController
import com.yidhan.core.export.ExportCopy
import com.yidhan.core.export.ExportFile
import com.yidhan.core.export.ExportFormat
import com.yidhan.core.export.ExportState
import com.yidhan.core.library.LibraryCopy
import com.yidhan.core.session.BiometricSetting
import com.yidhan.core.session.DeletionCopy
import com.yidhan.core.settings.AppSettings
import com.yidhan.core.settings.AutoLockChoice
import com.yidhan.core.settings.SettingChoice
import com.yidhan.core.settings.SettingsCopy
import com.yidhan.core.settings.TextSizeChoice
import com.yidhan.core.settings.ThemeChoice

/** Settings, bound to [settings] and [exports]. A lock takes it away with the library. */
@Composable
internal fun SettingsRoot(
    user: LowercaseUuid,
    settings: AppSettings,
    biometrics: BiometricSetting?,
    onBiometrics: (Boolean) -> Unit,
    exports: ExportController,
    onSaveFile: (ExportFile) -> Unit,
    restorer: BackupRestorer,
    onPickBackup: () -> Unit,
    onLetGo: () -> Unit,
    onDone: () -> Unit,
    recovery: RecoveryControls? = null,
) {
    val theme by settings.theme.collectAsState()
    val textSize by settings.textSize.collectAsState()
    var autoLock by remember(user) { mutableStateOf(settings.autoLock(user)) }
    val export by exports.state.collectAsState()
    val restore by restorer.state.collectAsState()
    // Again after a key was made from here: this screen comes back then.
    LaunchedEffect(user) { recovery?.onRefresh?.invoke() }
    BackHandler(onBack = onDone)
    SettingsScreen(
        theme ?: if (isSystemInDarkTheme()) ThemeChoice.DARK else ThemeChoice.LIGHT, settings::setTheme,
        textSize, settings::setTextSize,
        autoLock, {
            autoLock = it
            settings.setAutoLock(it, user)
        },
        biometrics, onBiometrics,
        export, onExport = { exports.prepare(it) }, onSaveFile, onStopExport = exports::stop,
        onBackUp = {
            exports.backUp(it)
            it.fill('\u0000')
        },
        if (restorer.isFor(user)) RestoreControls(restorer.shownTo(user, restore), onPickBackup, { restorer.open(it) }, { restorer.confirm() }, restorer::cancel) else null,
        onLetGo, onDone, recovery,
    )
}

/**
 * Settings (`SettingsScreen.swift`): plain rows on the page. Takes plain values, so the debug
 * gallery can show any state.
 *
 * To add a setting, put a [SettingsAction] or a [ChoiceRow] in the [SettingsSection] it belongs
 * to: one about this phone under "On this device", one about the account under "Account".
 */
@Composable
internal fun SettingsScreen(
    theme: ThemeChoice,
    onTheme: (ThemeChoice) -> Unit,
    textSize: TextSizeChoice,
    onTextSize: (TextSizeChoice) -> Unit,
    autoLock: AutoLockChoice,
    onAutoLock: (AutoLockChoice) -> Unit,
    /** Null: this phone has no fingerprint unlock, so no row. */
    biometrics: BiometricSetting?,
    onBiometrics: (Boolean) -> Unit,
    export: ExportState,
    onExport: (ExportFormat) -> Unit,
    onSaveFile: (ExportFile) -> Unit,
    onStopExport: () -> Unit,
    /** Makes an encrypted backup with this passphrase, and empties it. */
    onBackUp: (CharArray) -> Unit,
    /** Null: this account may not restore, so no row. */
    restore: RestoreControls?,
    onLetGo: () -> Unit,
    onDone: () -> Unit,
    /** Null: nothing to say about a recovery key, so no section. */
    recovery: RecoveryControls? = null,
) = Column(Modifier.fillMaxSize().background(Theme.colors.bgPrimary)) {
    TopBar(SettingsCopy.TITLE, start = { IconButton(R.drawable.ic_back, LibraryCopy.BACK, onDone) })
    Box(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState())
            .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Bottom)),
        contentAlignment = Alignment.TopCenter,
    ) {
        Column(Modifier.widthIn(max = 640.dp).padding(start = 20.dp, top = 8.dp, end = 20.dp, bottom = 32.dp), Arrangement.spacedBy(32.dp)) {
            SettingsSection(SettingsCopy.APPEARANCE) {
                ChoiceRow(SettingsCopy.THEME, ThemeChoice.entries, theme, onTheme)
                ChoiceRow(SettingsCopy.TEXT_SIZE, TextSizeChoice.entries, textSize, onTextSize, SettingsCopy.TEXT_SIZE_HINT)
                SettingsHint(SettingsCopy.DEVICE_HINT)
            }
            SettingsSection(SettingsCopy.ON_THIS_DEVICE) {
                ChoiceRow(SettingsCopy.AUTO_LOCK, AutoLockChoice.entries, autoLock, onAutoLock, SettingsCopy.autoLockHint(biometrics?.takeIf { it.isOn }?.kind))
                if (biometrics != null) {
                    val label = if (biometrics.isOn) BiometricCopy.turnOff(biometrics.kind) else BiometricCopy.turnOn(biometrics.kind)
                    SettingsAction(label, { onBiometrics(!biometrics.isOn) }, isEnabled = !biometrics.isWorking)
                }
            }
            if (recovery != null) RecoveryKeySection(recovery)
            SettingsSection(SettingsCopy.YOUR_NOTES) {
                if (export.format in ExportFormat.PLAIN) ExportStatus(export, onExport, onSaveFile, onStopExport) else {
                    for (format in ExportFormat.PLAIN) SettingsAction(ExportCopy.action(format), { onExport(format) })
                    SettingsHint("${ExportCopy.NOT_ENCRYPTED} ${ExportCopy.FULL_BACKUP_HINT}")
                }
            }
            SettingsSection(BackupCopy.SECTION) { BackupRows(export, onBackUp, onSaveFile, onStopExport, restore) }
            SettingsSection(DeletionCopy.SECTION) { SettingsAction(DeletionCopy.LET_GO_LINK, onLetGo) }
            SettingsSection(SettingsCopy.ABOUT) {
                val browser = LocalUriHandler.current
                SettingsAction(SettingsCopy.PRIVACY_POLICY, {
                    try {
                        browser.openUri(SettingsCopy.PRIVACY_POLICY_URL)
                    } catch (_: IllegalArgumentException) {
                        // No browser on this phone.
                    }
                })
                Row(Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}, Arrangement.SpaceBetween) {
                    SettingsLabel(SettingsCopy.VERSION)
                    BasicText("${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})", style = sans(16, 22, Theme.colors.textSecondary))
                }
            }
        }
    }
}

/** The export that is running, ready or failed. */
@Composable
internal fun ExportStatus(state: ExportState, onExport: (ExportFormat) -> Unit, onSaveFile: (ExportFile) -> Unit, onStop: () -> Unit) {
    when (state) {
        ExportState.Idle -> Unit
        is ExportState.Preparing -> {
            SettingsStatus(ExportCopy.preparing(state.format))
            SettingsAction(ExportCopy.CANCEL, onStop)
        }
        is ExportState.Failed -> {
            SessionNotice(ExportCopy.failure(state))
            SettingsAction(LibraryCopy.RETRY, { onExport(state.format) })
            SettingsAction(ExportCopy.CANCEL, onStop)
        }
        is ExportState.Ready -> {
            val files = state.export.files
            ExportCopy.lines(state.export, state.format).forEachIndexed { index, line -> if (index == 0) SettingsStatus(line) else SettingsHint(line) }
            files.forEachIndexed { index, file ->
                val isSaved = file in state.saved
                if (isSaved) SettingsStatus(if (files.size == 1) ExportCopy.SAVED else ExportCopy.savedPart(index + 1, files.size))
                else SettingsAction(if (files.size == 1) ExportCopy.SAVE else ExportCopy.savePart(index + 1, files.size), { onSaveFile(file) })
            }
            if (state.saveFailed) SessionNotice(ExportCopy.SAVE_FAILED)
            SettingsAction(if (state.saved.size == files.size) ExportCopy.DONE else ExportCopy.CANCEL, onStop)
        }
    }
}

@Composable
internal fun SettingsSection(title: String, content: @Composable ColumnScope.() -> Unit) = Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
    BasicText(title, Modifier.semantics { heading() }, style = serif(14, 20, Theme.colors.textSecondary, semibold = true))
    content()
}

/** A row that does something. */
@Composable
internal fun SettingsAction(label: String, onClick: () -> Unit, isEnabled: Boolean = true) = Box(
    Modifier.fillMaxWidth().clickable(isEnabled, role = Role.Button, onClick = onClick).heightIn(min = 48.dp).padding(vertical = 8.dp),
    contentAlignment = Alignment.CenterStart,
) {
    BasicText(label, style = sans(17, 22, if (isEnabled) Theme.colors.accentText else Theme.colors.textTertiary))
}

/** A small set of choices, as words in a row. The chosen one is underlined (`DESIGN.md`, Choices are words). */
@Composable
internal fun <T : SettingChoice> ChoiceRow(label: String, choices: List<T>, chosen: T, onChoose: (T) -> Unit, hint: String? = null, isEnabled: Boolean = true) = Column {
    SettingsLabel(label)
    FlowRow(Modifier.selectableGroup().semantics { contentDescription = label }, Arrangement.spacedBy(20.dp)) {
        for (choice in choices) {
            val isChosen = choice == chosen
            Box(
                Modifier.selectable(isChosen, isEnabled, Role.RadioButton) { onChoose(choice) }.heightIn(min = 48.dp).widthIn(min = 48.dp),
                contentAlignment = Alignment.CenterStart,
            ) {
                BasicText(
                    choice.label,
                    style = sans(16, 22, if (isChosen) Theme.colors.accentText else Theme.colors.textSecondary, semibold = isChosen)
                        .copy(textDecoration = if (isChosen) TextDecoration.Underline else null),
                )
            }
        }
    }
    if (hint != null) SettingsHint(hint)
}

@Composable
private fun SettingsLabel(text: String) = BasicText(text, style = sans(17, 22, Theme.colors.textPrimary))

@Composable
internal fun SettingsHint(text: String) = BasicText(text, style = sans(14, 20, Theme.colors.textSecondary))

/** Read out when it appears. */
@Composable
private fun SettingsStatus(text: String) =
    BasicText(text, Modifier.semantics { liveRegion = LiveRegionMode.Polite }, style = sans(17, 22, Theme.colors.textPrimary))
