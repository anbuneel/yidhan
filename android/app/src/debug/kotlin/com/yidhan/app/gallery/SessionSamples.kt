package com.yidhan.app.gallery

import androidx.compose.runtime.Composable
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import com.yidhan.app.biometric.BiometricNoteCard
import com.yidhan.app.biometric.BiometricQuestionCard
import com.yidhan.app.session.LetGoQuestionCard
import com.yidhan.app.session.LettingGoOpeningScreen
import com.yidhan.app.session.LettingGoScreen
import com.yidhan.app.session.NewPassphraseScreen
import com.yidhan.app.session.NotConfiguredScreen
import com.yidhan.app.session.ReauthScreen
import com.yidhan.app.session.RecoveryKeyScreen
import com.yidhan.app.session.RecoveryKitScreen
import com.yidhan.app.session.RecoveryReminderLine
import com.yidhan.app.session.SessionBanner
import com.yidhan.app.session.SetupCheckWordsScreen
import com.yidhan.app.session.SetupConfirmKeyScreen
import com.yidhan.app.session.SetupKeyScreen
import com.yidhan.app.session.SetupPassphraseScreen
import com.yidhan.app.session.SignInScreen
import com.yidhan.app.session.SignOutQuestionCard
import com.yidhan.app.session.UnlockScreen
import com.yidhan.app.session.WelcomeBackScreen
import com.yidhan.core.biometric.BiometricCopy
import com.yidhan.core.biometric.BiometricKind
import com.yidhan.core.session.BiometricOffer
import com.yidhan.core.session.DeletionCopy
import com.yidhan.core.session.DeletionIdentity
import com.yidhan.core.session.OAuthProvider
import com.yidhan.core.session.RecoveryCopy
import com.yidhan.core.session.RecoveryKitCopy
import com.yidhan.core.session.RecoveryKitState
import com.yidhan.core.session.SetupCopy
import com.yidhan.core.session.SignInErrorText
import com.yidhan.core.session.UnlockCopy
import com.yidhan.core.session.UnsentWork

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
    "unlock, with a fingerprint" to { UnlockSample(biometrics = BiometricOffer(BiometricKind.FINGERPRINT, startsItself = false)) },
    "unlock, fingerprints changed" to { UnlockSample(BiometricCopy.changed(BiometricKind.FINGERPRINT)) },
    "fingerprint question" to { BiometricQuestionCard(BiometricKind.FINGERPRINT, onTurnOn = {}, onNotNow = {}) },
    "fingerprint not turned on" to { BiometricNoteCard(BiometricCopy.NOT_CONFIRMED, onDismiss = {}) },
    "sign out with unsent notes" to { SignOutQuestionCard(UnsentWork.Notes(3), onSignOut = {}, onCancel = {}) },
    "recovery key" to { RecoveryKeyScreen(notice = null, isWorking = false, onSubmit = {}, onUsePassphrase = {}) },
    "recovery key, wrong key" to { RecoveryKeyScreen(RecoveryCopy.WRONG_KEY, isWorking = false, onSubmit = {}, onUsePassphrase = {}) },
    "recovery key, working" to { RecoveryKeyScreen(notice = null, isWorking = true, onSubmit = {}, onUsePassphrase = {}) },
    "new passphrase" to { NewPassphraseScreen(error = null, isWorking = false, onSave = { _, _ -> }, onCancel = {}) },
    "new passphrase, offline" to { NewPassphraseScreen(RecoveryCopy.OFFLINE, isWorking = false, onSave = { _, _ -> }, onCancel = {}) },
    "new passphrase, saving" to { NewPassphraseScreen(error = null, isWorking = true, onSave = { _, _ -> }, onCancel = {}) },
    "setup, suggestion" to { SetupSample() },
    "setup, preparing" to { SetupSample(isWorking = true) },
    "setup, my own" to { SetupSample(error = SetupCopy.MISMATCH, startsWithOwn = true) },
    "setup, recovery key" to { SetupKeyScreen(FAKE_KEY, onSaved = {}, onBack = {}) },
    "setup, confirm the key" to { SetupConfirmSample(error = null, isWorking = false) },
    "setup, not saved yet" to { SetupConfirmSample(SetupCopy.NOT_SAVED_YET, isWorking = false) },
    "setup, saving" to { SetupConfirmSample(error = null, isWorking = true) },
    "setup, check the words" to { SetupWordsSample() },
    "setup, wrong words" to { SetupWordsSample(SetupCopy.WRONG_WORDS) },
    "setup, opening" to { SetupWordsSample(isWorking = true) },
    "make a recovery key" to { KitSample(RecoveryKitState(RecoveryKitState.Step.PREPARING)) },
    "make a recovery key, offline" to {
        KitSample(RecoveryKitState(RecoveryKitState.Step.FAILED, error = RecoveryKitCopy.OFFLINE, canTryAgain = true))
    },
    "make a recovery key, replace" to { KitSample(RecoveryKitState(RecoveryKitState.Step.SHOW, FAKE_KEY, replacesKey = true)) },
    "make a recovery key, may not have saved" to {
        KitSample(RecoveryKitState(RecoveryKitState.Step.CONFIRM, FAKE_KEY, RecoveryKitCopy.MAY_NOT_HAVE_SAVED))
    },
    "recovery key reminder" to { RecoveryReminderLine(onMake = {}, onNotNow = {}) },
    "letting go, checking" to { LettingGoOpeningScreen(error = null, onRetry = {}, onCancel = {}) },
    "letting go, offline" to { LettingGoOpeningScreen(DeletionCopy.OFFLINE, onRetry = {}, onCancel = {}) },
    "letting go" to { LettingGoScreen("9 January 2027", onLetGo = {}, onCancel = {}) },
    "letting go with unsent notes" to { LetGoQuestionCard(UnsentWork.Notes(3), "9 January 2027", onLetGo = {}, onCancel = {}) },
    "confirm it's you, password" to { ReauthSample(codeProvider = null, error = DeletionCopy.WRONG_SECRET) },
    "confirm it's you, send a code" to { ReauthSample("Google") },
    "confirm it's you, code" to { ReauthSample("Google", codeSent = true) },
    "confirm it's you, verifying" to { ReauthSample("Google", codeSent = true, isWorking = true) },
    "welcome back" to { WelcomeBackScreen(daysRemaining = 9, error = null, isWorking = false, onStay = {}, onContinue = {}) },
    "welcome back, offline" to { WelcomeBackScreen(daysRemaining = 0, DeletionCopy.OFFLINE, isWorking = false, onStay = {}, onContinue = {}) },
    "banner" to {
        SignInScreen(error = null, isWorking = false, oauthProvider = null, onSignIn = { _, _ -> }, onProvider = {})
        SessionBanner(DeletionCopy.farewell("9 January 2027"), onHide = {})
    },
    "not configured" to { NotConfiguredScreen() },
)

@Composable
private fun UnlockSample(
    notice: String? = null,
    lockoutSeconds: Int? = null,
    isWorking: Boolean = false,
    hasRecoveryKey: Boolean = false,
    biometrics: BiometricOffer? = null,
) = UnlockScreen(notice, lockoutSeconds, isWorking, hasRecoveryKey, onUnlock = {}, onUseRecoveryKey = {}, onSignOut = {}, biometrics)

/** Every one of its 32 bytes is zero. */
private const val FAKE_KEY = "AAAA-AAAA-AAAA-AAAA-AAAA-AAAA-AAAA-AAAA-AAAA-AAAA-AAAA-AAAA-AAAA"

@Composable
private fun SetupSample(error: String? = null, isWorking: Boolean = false, startsWithOwn: Boolean = false) = SetupPassphraseScreen(
    "maple-orbit-velvet-harbor-candle-ripple", error, isWorking, onAnother = {}, onUseSuggestion = {}, onUseOwn = { _, _ -> }, onSignOut = {}, remember { mutableStateOf(startsWithOwn) },
)

@Composable
private fun SetupConfirmSample(error: String?, isWorking: Boolean) =
    SetupConfirmKeyScreen(FAKE_KEY, error, isWorking, onSave = {}, onShowAgain = {}, onBack = {})

@Composable
private fun SetupWordsSample(error: String? = null, isWorking: Boolean = false) =
    SetupCheckWordsScreen(listOf(1, 4), error, isWorking, onOpen = {}, onShowAgain = {})

@Composable
private fun KitSample(state: RecoveryKitState) = RecoveryKitScreen(state, onTryAgain = {}, onSaved = {}, onSave = {}, onShowAgain = {}, onCancel = {})

@Composable
private fun ReauthSample(codeProvider: String?, codeSent: Boolean = false, error: String? = null, isWorking: Boolean = false) =
    ReauthScreen(DeletionIdentity(codeProvider, "a@example.test"), codeSent, error, isWorking, onSendCode = {}, onConfirm = {}, onCancel = {})
