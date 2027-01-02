package com.yidhan.app.session

import android.content.ActivityNotFoundException
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import com.yidhan.app.LogoScreen
import com.yidhan.app.biometric.BiometricQuestion
import com.yidhan.app.biometric.StartBiometricsIfDue
import com.yidhan.app.library.LibraryRoot
import com.yidhan.app.library.LibraryTools
import com.yidhan.app.settings.CreateExportFile
import com.yidhan.core.export.ExportFile
import com.yidhan.core.library.Library
import com.yidhan.core.session.AppSession
import com.yidhan.core.session.SessionState
import com.yidhan.core.session.UnlockCopy
import com.yidhan.core.session.UnlockNotice
import com.yidhan.core.sync.ClientVersionStatus
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.delay

/** Shows the screen [session] is on. */
@Composable
fun SessionRoot(session: AppSession, library: Library, tools: LibraryTools) {
    val state by session.state.collectAsState()
    // Here and not in settings: a lock while the file screen is open must still get its answer, to take the empty file back.
    val files = rememberLauncherForActivityResult(CreateExportFile()) { tools.saver.picked(it) }
    val backups = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { tools.restorer.picked(it) }
    // Above the cover, so Cancel in "Letting go" comes back to settings. A lock closes it.
    var isSettingsOpen by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(state.screen) { if (state.screen != SessionState.Screen.UNLOCKED) isSettingsOpen = false }
    LaunchedEffect(session) { session.start() }
    LaunchedEffect(state.user) { if (state.user != null) session.deletion.checkAfterSignIn() }
    DeletionCover(session.deletion) {
        SessionScreen(
            session, library, tools, state, isSettingsOpen, onSettings = { isSettingsOpen = it },
            onSaveFile = { file ->
                tools.saver.asking(file)
                try {
                    files.launch(file)
                } catch (_: ActivityNotFoundException) {
                    tools.saver.notAsked()
                }
            },
            onPickBackup = {
                tools.restorer.asking()
                try {
                    // Android knows no type for a .yidhan file. Any file can be picked, and one that is no backup is refused.
                    backups.launch(arrayOf("*/*"))
                } catch (_: ActivityNotFoundException) {
                    tools.restorer.notAsked()
                }
            },
        )
    }
    // Over the cover too: "Continue letting go" signs out.
    state.signOutQuestion?.let { SignOutQuestion(it, onSignOut = session::confirmSignOut, onCancel = session::cancelSignOut) }
}

@Composable
private fun SessionScreen(
    session: AppSession,
    library: Library,
    tools: LibraryTools,
    state: SessionState,
    isSettingsOpen: Boolean,
    onSettings: (isOpen: Boolean) -> Unit,
    onSaveFile: (ExportFile) -> Unit,
    onPickBackup: () -> Unit,
) {
    when (state.screen) {
        SessionState.Screen.NOT_CONFIGURED -> NotConfiguredScreen()
        SessionState.Screen.STARTING -> LogoScreen()
        SessionState.Screen.SIGN_IN -> {
            val context = LocalContext.current
            SignInScreen(
                state.signInError, state.isWorking, state.oauthProvider,
                onSignIn = { email, password -> session.signIn(email, password) },
                onProvider = { provider -> session.signIn(provider, context::openSignInTab) },
            )
        }
        SessionState.Screen.SET_UP -> {
            val clientVersion by session.clientVersionGate.state.collectAsState()
            val isCheckingClientVersion by session.isCheckingClientVersion.collectAsState()
            SetupRoot(
                session.setup,
                onSignOut = { session.requestSignOut() },
                clientOutdated = clientVersion as? ClientVersionStatus.ClientOutdated,
                isCheckingClientVersion = isCheckingClientVersion,
                onCheckClientVersion = { session.recheckClientVersion() },
            )
        }
        SessionState.Screen.LOCKED -> if (state.usesRecoveryKey) {
            BackHandler { session.usePassphrase() }
            val notice = (state.unlockNotice as? UnlockNotice.Message)?.text
            RecoveryKeyScreen(notice, state.isWorking, onSubmit = { session.unlockWithRecoveryKey(it) }, onUsePassphrase = { session.usePassphrase() })
        } else {
            val lockout = lockoutSeconds(session, state)
            val notice = when (val shown = state.unlockNotice) {
                null -> null
                is UnlockNotice.Message -> shown.text
                // Gone when the minute is over.
                UnlockNotice.LockedOut -> lockout?.let(UnlockCopy::lockedOut)
            }
            StartBiometricsIfDue(session)
            UnlockScreen(
                notice, lockout, state.isWorking, state.hasRecoveryKey, onUnlock = { session.unlock(it) },
                onUseRecoveryKey = { session.useRecoveryKey() }, onSignOut = { session.requestSignOut() },
                biometrics = state.biometricOffer, onBiometrics = { session.unlockWithBiometrics() },
            )
        }
        SessionState.Screen.NEW_PASSPHRASE -> {
            BackHandler { session.cancelRecovery() }
            NewPassphraseScreen(
                state.newPassphraseError, state.isWorking,
                onSave = { passphrase, confirmation -> session.saveNewPassphrase(passphrase, confirmation) },
                onCancel = { session.cancelRecovery() },
            )
        }
        SessionState.Screen.UNLOCKED -> {
            val setting = state.biometricSetting
            val kit by session.recoveryKit.state.collectAsState()
            val clientVersion by session.clientVersionGate.state.collectAsState()
            // Keeps the list and settings where they were while the recovery key is on screen.
            val kept = rememberSaveableStateHolder()
            if (kit.step != null) return RecoveryKitRoot(session.recoveryKit, kit)
            kept.SaveableStateProvider("library") { LibraryRoot(
                library, checkNotNull(state.user).id, tools, isSettingsOpen, onSettings, onSaveFile, onPickBackup,
                onLock = { session.lock() }, onSignOut = { session.requestSignOut() }, onLetGo = { session.deletion.begin() },
                setting, onBiometrics = { session.setBiometrics(it) },
                RecoveryControls(
                    state.recoveryKeyState, clientVersion is ClientVersionStatus.ClientOutdated, kit.savedKey,
                    onMake = { session.recoveryKit.open(fromSettings = it) }, onRefresh = { session.refreshRecoveryKeyState() },
                    onSettingsClosed = session.recoveryKit::clearSaved,
                ),
            ) }
            if (setting != null) BiometricQuestion(
                setting, onTurnOn = { session.setBiometrics(true) }, onNotNow = { session.declineBiometrics() },
                onDismissNote = { session.dismissBiometricNote() },
            )
        }
    }
}

/** The lockout's seconds, counted down while there is one. It outlasts a lock and a sign-out. */
@Composable
private fun lockoutSeconds(session: AppSession, state: SessionState): Int? {
    val seconds by produceState(session.lockoutSecondsRemaining(), state) {
        value = session.lockoutSecondsRemaining()
        while (value != null) {
            delay(1.seconds)
            value = session.lockoutSecondsRemaining()
        }
    }
    return seconds
}
