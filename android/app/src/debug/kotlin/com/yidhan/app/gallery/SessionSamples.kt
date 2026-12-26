package com.yidhan.app.gallery

import androidx.compose.runtime.Composable
import com.yidhan.app.biometric.BiometricNoteCard
import com.yidhan.app.biometric.BiometricQuestionCard
import com.yidhan.app.session.NeedsWebSetupScreen
import com.yidhan.app.session.NewPassphraseScreen
import com.yidhan.app.session.NotConfiguredScreen
import com.yidhan.app.session.RecoveryKeyScreen
import com.yidhan.app.session.SignInScreen
import com.yidhan.app.session.UnlockScreen
import com.yidhan.app.session.UnlockedScreen
import com.yidhan.core.biometric.BiometricCopy
import com.yidhan.core.biometric.BiometricKind
import com.yidhan.core.session.BiometricOffer
import com.yidhan.core.session.RecoveryCopy
import com.yidhan.core.session.SignInErrorText
import com.yidhan.core.session.UnlockCopy

/** The sign-in and unlock screens in each state, with no server behind them. */
val sessionSamples: List<Pair<String, @Composable () -> Unit>> = listOf(
    "sign in" to { SignInScreen(error = null, isWorking = false, onSignIn = { _, _ -> }) },
    "sign in, refused" to { SignInScreen(SignInErrorText.INVALID_CREDENTIALS, isWorking = false, onSignIn = { _, _ -> }) },
    "sign in, working" to { SignInScreen(error = null, isWorking = true, onSignIn = { _, _ -> }) },
    "unlock" to { UnlockSample() },
    "unlock, with a recovery key" to { UnlockSample(hasRecoveryKey = true) },
    "unlock, wrong passphrase" to { UnlockSample(UnlockCopy.wrongPassphrase(4)) },
    "unlock, working" to { UnlockSample(isWorking = true) },
    "unlock, locked out" to { UnlockSample(UnlockCopy.lockedOut(42), lockoutSeconds = 42) },
    "unlock, with a fingerprint" to { UnlockSample(biometrics = BiometricOffer(BiometricKind.FINGERPRINT, startsItself = false)) },
    "unlock, fingerprints changed" to { UnlockSample(BiometricCopy.changed(BiometricKind.FINGERPRINT)) },
    "fingerprint question" to { BiometricQuestionCard(BiometricKind.FINGERPRINT, onTurnOn = {}, onNotNow = {}) },
    "fingerprint not turned on" to { BiometricNoteCard(BiometricCopy.NOT_CONFIRMED, onDismiss = {}) },
    "recovery key" to { RecoveryKeyScreen(notice = null, isWorking = false, onSubmit = {}, onUsePassphrase = {}) },
    "recovery key, wrong key" to { RecoveryKeyScreen(RecoveryCopy.WRONG_KEY, isWorking = false, onSubmit = {}, onUsePassphrase = {}) },
    "recovery key, working" to { RecoveryKeyScreen(notice = null, isWorking = true, onSubmit = {}, onUsePassphrase = {}) },
    "new passphrase" to { NewPassphraseScreen(error = null, isWorking = false, onSave = { _, _ -> }, onCancel = {}) },
    "new passphrase, offline" to { NewPassphraseScreen(RecoveryCopy.OFFLINE, isWorking = false, onSave = { _, _ -> }, onCancel = {}) },
    "new passphrase, saving" to { NewPassphraseScreen(error = null, isWorking = true, onSave = { _, _ -> }, onCancel = {}) },
    "finish setup on the web" to { NeedsWebSetupScreen(onSignOut = {}) },
    "not configured" to { NotConfiguredScreen() },
    "unlocked" to { UnlockedScreen(onLock = {}, onSignOut = {}) },
)

@Composable
private fun UnlockSample(
    notice: String? = null,
    lockoutSeconds: Int? = null,
    isWorking: Boolean = false,
    hasRecoveryKey: Boolean = false,
    biometrics: BiometricOffer? = null,
) = UnlockScreen(notice, lockoutSeconds, isWorking, hasRecoveryKey, onUnlock = {}, onUseRecoveryKey = {}, onSignOut = {}, biometrics)
