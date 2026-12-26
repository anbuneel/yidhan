package com.yidhan.app.biometric

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.assertIsNotFocused
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.yidhan.app.session.SessionRoot
import com.yidhan.app.theme.YidhanTheme
import com.yidhan.core.biometric.BiometricCopy
import com.yidhan.core.biometric.BiometricItemInfo
import com.yidhan.core.biometric.BiometricKind
import com.yidhan.core.biometric.BiometricStop
import com.yidhan.core.biometric.FakeBiometricStore
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.Library
import com.yidhan.core.library.LibraryCopy
import com.yidhan.core.session.AppSession
import com.yidhan.core.session.AuthGateway
import com.yidhan.core.session.FakeDeletion
import com.yidhan.core.session.OAuthRequest
import com.yidhan.core.session.RecoveryCopy
import com.yidhan.core.session.SignedInUser
import com.yidhan.core.session.UnlockCopy
import com.yidhan.core.vault.FakeAccountStore
import com.yidhan.core.vault.PassphraseUnlock
import com.yidhan.core.vault.RecoveryVector
import com.yidhan.core.vault.vaultDerivation
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import org.junit.Rule
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** Fingerprint unlock on the screens, over a phone in memory. Every key and passphrase is fake. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], qualifiers = "w400dp-h800dp-xhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class BiometricScreensTest {
    @get:Rule
    val compose = createComposeRule()

    private val account = RecoveryVector.account
    private val biometrics = FakeBiometricStore()
    private val button = BiometricCopy.unlockButton(BiometricKind.FINGERPRINT)
    private val passphraseField get() = compose.onNodeWithContentDescription(UnlockCopy.FIELD_LABEL)

    /** The screen's own lifecycle, which a test moves. */
    private val owner = object : LifecycleOwner {
        override val lifecycle = LifecycleRegistry(this)
    }

    private fun moveTo(state: Lifecycle.State) = compose.runOnUiThread { owner.lifecycle.currentState = state }

    private fun waitFor(text: String) =
        compose.waitUntil(30_000) { compose.onAllNodesWithText(text).fetchSemanticsNodes().isNotEmpty() }

    /** The app started with a stored sign-in. */
    private fun launch(): AppSession {
        val store = FakeAccountStore(account.userId, account.metadata)
        val gateway = object : AuthGateway {
            override val metadataReader = store
            override fun metadataStore(userId: LowercaseUuid, mayWrite: suspend () -> Boolean) = store
            override fun accountSetupStore(userId: LowercaseUuid, mayWrite: suspend () -> Boolean) = store
            override val deletion = FakeDeletion()
            override suspend fun restoreSession() = SignedInUser(account.userId)
            override suspend fun signIn(email: String, password: String) = SignedInUser(account.userId)
            override fun authorizeUrl(request: OAuthRequest) = error("not used")
            override suspend fun signIn(code: String, request: OAuthRequest) = error("not used")
            override suspend fun signOut() = Unit
        }
        val scope = CoroutineScope(Dispatchers.Main.immediate)
        val session = AppSession(
            gateway, scope, PassphraseUnlock(vaultDerivation)::unlock, { 5.seconds }, { vaultDerivation },
            biometrics = biometrics,
        )
        val library = Library(session, null, scope)
        compose.setContent {
            CompositionLocalProvider(LocalLifecycleOwner provides owner) { YidhanTheme(false) { SessionRoot(session, library) } }
        }
        return session
    }

    private fun turnedOn() = biometrics.plant(account.master(), assertNotNull(BiometricItemInfo.of(account.master(), account.account)))

    @Test
    fun `the prompt waits until the app is in front, with no keyboard behind it, then opens the notes`() {
        turnedOn()
        val matched = CompletableDeferred<Unit>()
        biometrics.duringPrompt = matched::await
        moveTo(Lifecycle.State.STARTED)
        val session = launch()
        waitFor(button)
        assertEquals(0, biometrics.prompts)
        moveTo(Lifecycle.State.RESUMED)
        compose.waitForIdle()
        assertEquals(1, biometrics.prompts)
        passphraseField.assertIsNotFocused()
        assertNull(session.keyHolder.keys)
        matched.complete(Unit)
        waitFor(LibraryCopy.TITLE)
        assertNotNull(session.keyHolder.keys)
        compose.onAllNodesWithText(BiometricCopy.TURN_ON).assertCountEquals(0)
    }

    @Test
    fun `after Use passphrase the field has the keyboard, and the prompt opens only on a tap or a return`() {
        turnedOn()
        biometrics.stop = BiometricStop.CANCELLED
        moveTo(Lifecycle.State.RESUMED)
        val session = launch()
        waitFor(button)
        compose.waitForIdle()
        assertEquals(1, biometrics.prompts)
        passphraseField.assertIsFocused()
        compose.onNodeWithText(button).performClick()
        compose.waitForIdle()
        assertEquals(2, biometrics.prompts)
        moveTo(Lifecycle.State.CREATED)
        compose.runOnUiThread { session.didEnterBackground() }
        compose.waitForIdle()
        assertEquals(2, biometrics.prompts)
        moveTo(Lifecycle.State.RESUMED)
        compose.waitForIdle()
        assertEquals(3, biometrics.prompts)
        assertNull(session.keyHolder.keys)
    }

    @Test
    fun `the recovery screens have no fingerprint`() {
        turnedOn()
        biometrics.stop = BiometricStop.CANCELLED
        moveTo(Lifecycle.State.RESUMED)
        val session = launch()
        waitFor(button)
        compose.onNodeWithText(UnlockCopy.USE_RECOVERY_KEY).performClick()
        compose.onAllNodesWithText(button).assertCountEquals(0)
        compose.onNodeWithContentDescription(RecoveryCopy.FIELD_LABEL).performTextInput(RecoveryVector.recoveryKeyText)
        compose.onNodeWithText(RecoveryCopy.BUTTON).performClick()
        waitFor(RecoveryCopy.RESET_TITLE)
        biometrics.stop = null
        moveTo(Lifecycle.State.CREATED)
        compose.runOnUiThread { session.didEnterBackground() }
        moveTo(Lifecycle.State.RESUMED)
        compose.waitForIdle()
        compose.onAllNodesWithText(button).assertCountEquals(0)
        assertEquals(1, biometrics.prompts)
        assertNull(session.keyHolder.keys)
    }

    @Test
    fun `the question turns it on, says why when it cannot, and takes no for an answer`() {
        moveTo(Lifecycle.State.RESUMED)
        val session = launch()
        waitFor(UnlockCopy.TITLE)
        fun unlock() {
            compose.runOnUiThread { session.unlock(account.passphrase.toCharArray()) }
            waitFor(BiometricCopy.TURN_ON)
        }
        unlock()
        biometrics.stop = BiometricStop.CANCELLED
        compose.onNodeWithText(BiometricCopy.TURN_ON).performClick()
        waitFor(BiometricCopy.NOT_CONFIRMED)
        assertTrue(biometrics.isEmpty)
        compose.onNodeWithText(BiometricCopy.OK).performClick()
        compose.onAllNodesWithText(BiometricCopy.NOT_CONFIRMED).assertCountEquals(0)

        compose.runOnUiThread { session.lock() }
        unlock()
        biometrics.stop = null
        compose.onNodeWithText(BiometricCopy.TURN_ON).performClick()
        compose.waitUntil(5_000) { !biometrics.isEmpty }
        // The library's menu turns it off and on again.
        compose.onNodeWithContentDescription(LibraryCopy.MENU).performClick()
        compose.onNodeWithText(BiometricCopy.turnOff(BiometricKind.FINGERPRINT)).performClick()
        compose.waitForIdle()
        assertTrue(biometrics.isEmpty)
        compose.onNodeWithContentDescription(LibraryCopy.MENU).performClick()
        compose.onNodeWithText(BiometricCopy.turnOn(BiometricKind.FINGERPRINT)).performClick()
        compose.waitUntil(5_000) { !biometrics.isEmpty }

        compose.runOnUiThread { session.signOut() }
        assertTrue(biometrics.isEmpty)
        compose.runOnUiThread { session.signIn("a@example.test", "fake-password") }
        waitFor(UnlockCopy.TITLE)
        unlock()
        compose.onNodeWithText(BiometricCopy.NOT_NOW).performClick()
        compose.onAllNodesWithText(BiometricCopy.TURN_ON).assertCountEquals(0)
        compose.onNodeWithText(LibraryCopy.TITLE).assertIsDisplayed()
        assertTrue(biometrics.isEmpty && biometrics.hasDeclined(account.userId))
    }
}
