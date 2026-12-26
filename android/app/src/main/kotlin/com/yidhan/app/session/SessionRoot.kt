package com.yidhan.app.session

import android.content.ActivityNotFoundException
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import com.yidhan.app.LogoScreen
import com.yidhan.app.library.LibraryRoot
import com.yidhan.app.library.LibraryTools
import com.yidhan.core.library.Library
import com.yidhan.core.session.AppSession
import com.yidhan.core.session.SessionState
import com.yidhan.core.session.UnlockCopy
import com.yidhan.core.session.UnlockNotice
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.delay

/** Shows the screen [session] is on. */
@Composable
fun SessionRoot(session: AppSession, library: Library, tools: LibraryTools) {
    val state by session.state.collectAsState()
    // Here and not in settings: a lock while the file screen is open must still get its answer, to take the empty file back.
    val files = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/json")) { tools.saver.picked(it) }
    LaunchedEffect(session) { session.start() }
    when (state.screen) {
        SessionState.Screen.NOT_CONFIGURED -> NotConfiguredScreen()
        SessionState.Screen.STARTING -> LogoScreen()
        SessionState.Screen.SIGN_IN -> SignInScreen(state.signInError, state.isWorking, onSignIn = { email, password -> session.signIn(email, password) })
        SessionState.Screen.NEEDS_WEB_SETUP -> NeedsWebSetupScreen(onSignOut = { session.signOut() })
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
            UnlockScreen(
                notice, lockout, state.isWorking, state.hasRecoveryKey, onUnlock = { session.unlock(it) },
                onUseRecoveryKey = { session.useRecoveryKey() }, onSignOut = { session.signOut() },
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
        SessionState.Screen.UNLOCKED -> LibraryRoot(
            library, checkNotNull(state.user).id, tools,
            onSaveFile = { file ->
                tools.saver.asking(file)
                try {
                    files.launch(file.name)
                } catch (_: ActivityNotFoundException) {
                    tools.saver.notAsked()
                }
            },
            onLock = { session.lock() },
            onSignOut = { session.signOut() },
        )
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
