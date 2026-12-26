package com.yidhan.app.gallery

import androidx.compose.runtime.Composable
import com.yidhan.app.session.NeedsWebSetupScreen
import com.yidhan.app.session.NewPassphraseScreen
import com.yidhan.app.session.NotConfiguredScreen
import com.yidhan.app.session.RecoveryKeyScreen
import com.yidhan.app.session.SignInScreen
import com.yidhan.app.session.UnlockScreen
import com.yidhan.core.session.OAuthProvider
import com.yidhan.core.session.RecoveryCopy
import com.yidhan.core.session.SignInErrorText
import com.yidhan.core.session.UnlockCopy

/** The sign-in and unlock screens in each state, with no server behind them. */
val sessionSamples: List<Pair<String, @Composable () -> Unit>> = listOf(
    "sign in" to { SignInScreen(error = null, isWorking = false, oauthProvider = null, onSignIn = { _, _ -> }, onProvider = {}) },
    "sign in, refused" to { SignInScreen(SignInErrorText.INVALID_CREDENTIALS, isWorking = false, oauthProvider = null, onSignIn = { _, _ -> }, onProvider = {}) },
    "sign in, working" to { SignInScreen(error = null, isWorking = true, oauthProvider = null, onSignIn = { _, _ -> }, onProvider = {}) },
    "sign in, Google running" to { SignInScreen(error = null, isWorking = true, oauthProvider = OAuthProvider.GOOGLE, onSignIn = { _, _ -> }, onProvider = {}) },
    "unlock" to { UnlockSample() },
    "unlock, with a recovery key" to { UnlockSample(hasRecoveryKey = true) },
    "unlock, wrong passphrase" to { UnlockSample(UnlockCopy.wrongPassphrase(4)) },
    "unlock, working" to { UnlockSample(isWorking = true) },
    "unlock, locked out" to { UnlockSample(UnlockCopy.lockedOut(42), lockoutSeconds = 42) },
    "recovery key" to { RecoveryKeyScreen(notice = null, isWorking = false, onSubmit = {}, onUsePassphrase = {}) },
    "recovery key, wrong key" to { RecoveryKeyScreen(RecoveryCopy.WRONG_KEY, isWorking = false, onSubmit = {}, onUsePassphrase = {}) },
    "recovery key, working" to { RecoveryKeyScreen(notice = null, isWorking = true, onSubmit = {}, onUsePassphrase = {}) },
    "new passphrase" to { NewPassphraseScreen(error = null, isWorking = false, onSave = { _, _ -> }, onCancel = {}) },
    "new passphrase, offline" to { NewPassphraseScreen(RecoveryCopy.OFFLINE, isWorking = false, onSave = { _, _ -> }, onCancel = {}) },
    "new passphrase, saving" to { NewPassphraseScreen(error = null, isWorking = true, onSave = { _, _ -> }, onCancel = {}) },
    "finish setup on the web" to { NeedsWebSetupScreen(onSignOut = {}) },
    "not configured" to { NotConfiguredScreen() },
)

@Composable
private fun UnlockSample(notice: String? = null, lockoutSeconds: Int? = null, isWorking: Boolean = false, hasRecoveryKey: Boolean = false) =
    UnlockScreen(notice, lockoutSeconds, isWorking, hasRecoveryKey, onUnlock = {}, onUseRecoveryKey = {}, onSignOut = {})
