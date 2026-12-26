package com.yidhan.app.session

import android.graphics.Bitmap
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.junit4.StateRestorationTester
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performImeAction
import androidx.compose.ui.test.performTextInput
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import com.yidhan.app.AutoLockObserver
import com.yidhan.app.gallery.sessionSamples
import com.yidhan.app.theme.YidhanTheme
import com.yidhan.core.session.AppSession
import com.yidhan.core.session.AuthGateway
import com.yidhan.core.session.OAuthRequest
import com.yidhan.core.session.SignInCopy
import com.yidhan.core.session.SignedInUser
import com.yidhan.core.session.UnlockCopy
import com.yidhan.core.vault.FakeAccountStore
import com.yidhan.core.vault.PassphraseUnlock
import com.yidhan.core.vault.vaultDerivation
import com.yidhan.core.vault.webAccount
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.time.Duration
import kotlin.time.Duration.Companion.hours
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import org.junit.Rule
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** The sign-in and unlock screens, on the JVM. Every email, password and passphrase is fake. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], qualifiers = "w400dp-h800dp-xhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class SessionScreensTest {
    @get:Rule
    val compose = createComposeRule()

    private val passphraseField get() = compose.onNodeWithContentDescription(UnlockCopy.FIELD_LABEL)

    private var time: Duration = 5.seconds
    private val account = webAccount("migrated")

    /** The app's session with the real unlock, over an account in memory. */
    private fun appSession(): AppSession {
        val store = FakeAccountStore(account.userId, account.metadata)
        val gateway = object : AuthGateway {
            override val metadataReader = store
            override suspend fun restoreSession(): SignedInUser? = null
            override suspend fun signIn(email: String, password: String) = SignedInUser(account.userId)
            override fun authorizeUrl(request: OAuthRequest) = error("not used")
            override suspend fun signIn(code: String, request: OAuthRequest) = error("not used")
            override suspend fun signOut() = Unit
        }
        return AppSession(gateway, CoroutineScope(Dispatchers.Main.immediate), PassphraseUnlock(vaultDerivation)::unlock, { time })
    }

    // Where it should not fire

    @Test
    fun `nothing is sent while a field is empty, a lockout runs or work is under way`() {
        val sent = mutableListOf<String>()
        var lockout by mutableStateOf<Int?>(null)
        var isWorking by mutableStateOf(false)
        compose.setContent {
            YidhanTheme(false) { UnlockScreen(null, lockout, isWorking, onUnlock = { sent += String(it) }, onSignOut = {}) }
        }
        passphraseField.assertIsFocused().performImeAction()
        compose.onNodeWithText(UnlockCopy.BUTTON).assertIsNotEnabled()
        passphraseField.performTextInput("fake passphrase")
        lockout = 30
        compose.onNodeWithText(UnlockCopy.lockedButton(30)).assertIsNotEnabled()
        passphraseField.performImeAction()
        lockout = null
        isWorking = true
        compose.onNodeWithText(UnlockCopy.BUTTON_BUSY).assertIsNotEnabled()
        passphraseField.performImeAction()
        assertEquals(emptyList(), sent)
        isWorking = false
        compose.onNodeWithText(UnlockCopy.BUTTON).assertIsEnabled().performClick()
        assertEquals(listOf("fake passphrase"), sent)
        // The field is empty again, so a second tap sends nothing.
        compose.onNodeWithText(UnlockCopy.BUTTON).assertIsNotEnabled()
    }

    @Test
    fun `a typed passphrase is not in the saved state`() {
        val restoration = StateRestorationTester(compose)
        restoration.setContent { YidhanTheme(false) { UnlockScreen(null, null, false, {}, {}) } }
        passphraseField.performTextInput("fake secret")
        compose.onNodeWithText(UnlockCopy.BUTTON).assertIsEnabled()
        restoration.emulateSavedInstanceStateRestore()
        compose.onNodeWithText(UnlockCopy.BUTTON).assertIsNotEnabled()
    }

    @Test
    fun `a typed password is not in the saved state, and the email is`() {
        val restoration = StateRestorationTester(compose)
        restoration.setContent { YidhanTheme(false) { SignInScreen(null, false, null, { _, _ -> }, {}) } }
        compose.onNodeWithContentDescription(SignInCopy.EMAIL).performTextInput("a@example.test")
        compose.onNodeWithContentDescription(SignInCopy.PASSWORD).performTextInput("fake secret")
        compose.onNodeWithText(SignInCopy.BUTTON).assertIsEnabled()
        restoration.emulateSavedInstanceStateRestore()
        compose.onNodeWithText(SignInCopy.BUTTON).assertIsNotEnabled()
        compose.onNodeWithText("a@example.test").assertIsDisplayed()
    }

    // The whole way through

    @Test
    fun `sign in, wrong passphrase, unlock, auto-lock, lockout and sign out`() {
        val session = appSession()
        compose.setContent { YidhanTheme(false) { SessionRoot(session) } }
        compose.onNodeWithText(SignInCopy.BUTTON).assertIsNotEnabled()
        compose.onNodeWithContentDescription(SignInCopy.EMAIL).performTextInput("a@example.test")
        compose.onNodeWithContentDescription(SignInCopy.PASSWORD).performTextInput("fake-password")
        compose.onNodeWithText(SignInCopy.BUTTON).performClick()

        fun enter(passphrase: String, then: String) {
            passphraseField.performTextInput(passphrase)
            passphraseField.performImeAction()
            compose.waitUntil(30_000) { compose.onAllNodesWithText(then).fetchSemanticsNodes().isNotEmpty() }
        }
        enter("not the passphrase 1", UnlockCopy.wrongPassphrase(4))
        assertNull(session.keyHolder.keys)
        enter(account.passphrase, "Lock now")
        val key = assertNotNull(session.keyHolder.keys)
        val lifecycle = AutoLockObserver(session)
        val owner = object : LifecycleOwner {
            override val lifecycle: Lifecycle get() = error("not used")
        }
        compose.runOnIdle { lifecycle.onStop(owner) }
        time += 1.hours
        compose.runOnIdle { lifecycle.onStart(owner) }
        assertTrue(key.isWiped)
        for (left in 4 downTo 1) enter("not the passphrase 1", UnlockCopy.wrongPassphrase(left))
        enter("not the passphrase 1", UnlockCopy.lockedOut(60))
        time += 60.seconds
        compose.mainClock.advanceTimeBy(1_100)
        compose.waitUntil(5_000) { compose.onAllNodesWithText(UnlockCopy.BUTTON).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText(SignInCopy.SIGN_OUT).performClick()
        compose.onNodeWithText(SignInCopy.TITLE).assertIsDisplayed()
        // Nothing of the last account is left in the form.
        compose.onAllNodesWithText("a@example.test").assertCountEquals(0)
    }

    /** One PNG per gallery sample and theme, in `app/build/outputs/session-gallery/`. */
    @Test
    @Config(sdk = [35])
    fun `every session sample draws in light and dark`() {
        val folder = File("build/outputs/session-gallery").apply { mkdirs() }
        var sample by mutableStateOf(sessionSamples.first())
        var dark by mutableStateOf(false)
        compose.setContent { YidhanTheme(dark) { sample.second() } }
        for (next in sessionSamples) for (theme in listOf(false, true)) {
            sample = next
            dark = theme
            compose.waitForIdle()
            val image = compose.onRoot().captureToImage().asAndroidBitmap()
            val pixels = IntArray(image.width * image.height).also { image.getPixels(it, 0, image.width, 0, 0, image.width, image.height) }
            assertTrue(pixels.toSet().size > 10, "${next.first} drew nothing")
            File(folder, "${next.first.replace(", ", "-").replace(' ', '-')}-${if (theme) "dark" else "light"}.png").outputStream()
                .use { image.compress(Bitmap.CompressFormat.PNG, 100, it) }
        }
    }
}
