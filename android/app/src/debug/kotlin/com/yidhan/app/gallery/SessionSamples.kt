package com.yidhan.app.gallery

import androidx.compose.runtime.Composable
import com.yidhan.app.session.NeedsWebSetupScreen
import com.yidhan.app.session.NotConfiguredScreen
import com.yidhan.app.session.SignInScreen
import com.yidhan.app.session.UnlockScreen
import com.yidhan.app.session.UnlockedScreen
import com.yidhan.core.session.OAuthProvider
import com.yidhan.core.session.SignInErrorText
import com.yidhan.core.session.UnlockCopy

/** The sign-in and unlock screens in each state, with no server behind them. */
val sessionSamples: List<Pair<String, @Composable () -> Unit>> = listOf(
    "sign in" to { SignInScreen(error = null, isWorking = false, oauthProvider = null, onSignIn = { _, _ -> }, onProvider = {}) },
    "sign in, refused" to { SignInScreen(SignInErrorText.INVALID_CREDENTIALS, isWorking = false, oauthProvider = null, onSignIn = { _, _ -> }, onProvider = {}) },
    "sign in, working" to { SignInScreen(error = null, isWorking = true, oauthProvider = null, onSignIn = { _, _ -> }, onProvider = {}) },
    "sign in, Google running" to { SignInScreen(error = null, isWorking = true, oauthProvider = OAuthProvider.GOOGLE, onSignIn = { _, _ -> }, onProvider = {}) },
    "unlock" to { UnlockScreen(notice = null, lockoutSeconds = null, isWorking = false, onUnlock = {}, onSignOut = {}) },
    "unlock, wrong passphrase" to { UnlockScreen(UnlockCopy.wrongPassphrase(4), lockoutSeconds = null, isWorking = false, onUnlock = {}, onSignOut = {}) },
    "unlock, working" to { UnlockScreen(notice = null, lockoutSeconds = null, isWorking = true, onUnlock = {}, onSignOut = {}) },
    "unlock, locked out" to { UnlockScreen(UnlockCopy.lockedOut(42), lockoutSeconds = 42, isWorking = false, onUnlock = {}, onSignOut = {}) },
    "finish setup on the web" to { NeedsWebSetupScreen(onSignOut = {}) },
    "not configured" to { NotConfiguredScreen() },
    "unlocked" to { UnlockedScreen(onLock = {}, onSignOut = {}) },
)
