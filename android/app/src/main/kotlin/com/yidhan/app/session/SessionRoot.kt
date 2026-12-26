package com.yidhan.app.session

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.platform.LocalContext
import com.yidhan.app.LogoScreen
import com.yidhan.core.session.AppSession
import com.yidhan.core.session.SessionState
import com.yidhan.core.session.UnlockCopy
import com.yidhan.core.session.UnlockNotice
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.delay

/** Shows the screen [session] is on. */
@Composable
fun SessionRoot(session: AppSession) {
    val state by session.state.collectAsState()
    LaunchedEffect(session) { session.start() }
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
        SessionState.Screen.NEEDS_WEB_SETUP -> NeedsWebSetupScreen(onSignOut = { session.signOut() })
        SessionState.Screen.LOCKED -> {
            val lockout = lockoutSeconds(session, state)
            val notice = when (val shown = state.unlockNotice) {
                null -> null
                is UnlockNotice.Message -> shown.text
                // Gone when the minute is over.
                UnlockNotice.LockedOut -> lockout?.let(UnlockCopy::lockedOut)
            }
            UnlockScreen(notice, lockout, state.isWorking, onUnlock = { session.unlock(it) }, onSignOut = { session.signOut() })
        }
        SessionState.Screen.UNLOCKED -> UnlockedScreen(onLock = { session.lock() }, onSignOut = { session.signOut() })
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
