package com.yidhan.app.session

import android.content.Intent
import android.view.Window
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedDispatcher
import androidx.activity.compose.LocalActivity
import androidx.activity.compose.LocalOnBackPressedDispatcherOwner
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.junit4.StateRestorationTester
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performImeAction
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.test.core.app.ApplicationProvider
import com.yidhan.app.AutoLockObserver
import com.yidhan.app.drawSamples
import com.yidhan.app.gallery.sessionSamples
import com.yidhan.app.theme.YidhanTheme
import com.yidhan.core.export.ExportCopy
import com.yidhan.core.export.ExportFormat
import com.yidhan.core.export.ExportState
import com.yidhan.core.library.Library
import com.yidhan.core.library.LibraryCopy
import com.yidhan.core.library.LibraryRows
import com.yidhan.core.library.LibraryState
import com.yidhan.core.search.SearchCopy
import com.yidhan.core.search.SearchState
import com.yidhan.core.session.AppSession
import com.yidhan.core.session.RecoveryCopy
import com.yidhan.core.session.SignInCopy
import com.yidhan.core.session.UnlockCopy
import com.yidhan.core.settings.LibraryViewChoice
import com.yidhan.core.settings.SettingsCopy
import com.yidhan.core.vault.AccountVector
import com.yidhan.core.vault.RecoveryVector
import com.yidhan.core.vault.webAccount
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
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
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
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

    private val recoveryKeyField get() = compose.onNodeWithContentDescription(RecoveryCopy.FIELD_LABEL)

    private fun waitFor(text: String) =
        compose.waitUntil(30_000) { compose.onAllNodesWithText(text).fetchSemanticsNodes().isNotEmpty() }

    private var time: Duration = 5.seconds

    private fun appSession(account: AccountVector) = testSession(account, CoroutineScope(Dispatchers.Main.immediate)) { time }

    /** How often the library asked the server for notes. */
    private var pulls = 0

    private fun library(session: AppSession, account: AccountVector) =
        Library(session, { LibraryRows(account).two().also { pulls++ } }, CoroutineScope(Dispatchers.Main.immediate))

    private val stored = mutableMapOf<String, String>()
    private fun tools(library: Library) = testTools(library, stored)

    // Where it should not fire

    @Test
    fun `nothing is sent while a field is empty, a lockout runs or work is under way`() {
        val sent = mutableListOf<String>()
        var lockout by mutableStateOf<Int?>(null)
        var isWorking by mutableStateOf(false)
        compose.setContent {
            YidhanTheme(false) { UnlockScreen(null, lockout, isWorking, false, onUnlock = { sent += String(it) }, onUseRecoveryKey = {}, onSignOut = {}) }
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
    @OptIn(ExperimentalFoundationApi::class)
    fun `a text taken out of a field does not come back with undo`() {
        for (empty in listOf<TextFieldState.() -> Unit>({ assertEquals("fake secret", String(take())) }, { forget() })) {
            val field = TextFieldState()
            field.edit { append("fake ") }
            field.edit { append("secret") }
            assertTrue(field.undoState.canUndo)
            field.empty()
            assertEquals("", field.text.toString())
            assertFalse(field.undoState.canUndo)
            field.undoState.undo()
            assertEquals("", field.text.toString())
        }
    }

    @Test
    fun `a typed passphrase is not in the saved state`() {
        val restoration = StateRestorationTester(compose)
        restoration.setContent { YidhanTheme(false) { UnlockScreen(null, null, false, false, {}, {}, {}) } }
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

    @Test
    fun `a recovery key and a new passphrase are not in the saved state`() {
        val restoration = StateRestorationTester(compose)
        var resetting by mutableStateOf(false)
        restoration.setContent {
            YidhanTheme(false) { if (resetting) NewPassphraseScreen(null, false, { _, _ -> }, {}) else RecoveryKeyScreen(null, false, {}, {}) }
        }
        recoveryKeyField.performTextInput("FAKE-KEYS")
        compose.onNodeWithText(RecoveryCopy.BUTTON).assertIsEnabled()
        restoration.emulateSavedInstanceStateRestore()
        compose.onNodeWithText(RecoveryCopy.BUTTON).assertIsNotEnabled()
        resetting = true
        for (field in listOf(RecoveryCopy.NEW_PASSPHRASE, RecoveryCopy.CONFIRM)) compose.onNodeWithContentDescription(field).performTextInput("fake secret")
        compose.onNodeWithText(RecoveryCopy.SAVE).assertIsEnabled()
        restoration.emulateSavedInstanceStateRestore()
        compose.onNodeWithText(RecoveryCopy.SAVE).assertIsNotEnabled()
    }

    @Test
    fun `a recovery key is sent once, and is gone when the app leaves the front`() {
        val sent = mutableListOf<String>()
        val owner = object : LifecycleOwner {
            override val lifecycle = LifecycleRegistry(this)
        }
        compose.runOnUiThread { owner.lifecycle.currentState = Lifecycle.State.RESUMED }
        compose.setContent {
            CompositionLocalProvider(LocalLifecycleOwner provides owner) {
                YidhanTheme(false) { RecoveryKeyScreen(null, false, { sent += it }, {}) }
            }
        }
        recoveryKeyField.assertIsFocused().performTextInput("FAKE-KEYS")
        compose.runOnIdle { owner.lifecycle.handleLifecycleEvent(Lifecycle.Event.ON_STOP) }
        compose.onNodeWithText(RecoveryCopy.BUTTON).assertIsNotEnabled()
        recoveryKeyField.performImeAction()
        assertEquals(emptyList(), sent)
        recoveryKeyField.performTextInput("FAKE-KEYS")
        recoveryKeyField.performImeAction()
        recoveryKeyField.performImeAction()
        assertEquals(listOf("FAKE-KEYS"), sent)
    }

    @Test
    fun `nothing works twice while a key is checked or a passphrase saved`() {
        var resetting by mutableStateOf(false)
        compose.setContent {
            YidhanTheme(false) {
                if (resetting) {
                    NewPassphraseScreen(null, true, { _, _ -> error("saved twice") }, { error("cancelled during a save") })
                } else {
                    RecoveryKeyScreen(null, true, { error("sent twice") }, { error("left during a check") })
                }
            }
        }
        recoveryKeyField.performTextInput("FAKE-KEYS")
        recoveryKeyField.performImeAction()
        for (button in listOf(RecoveryCopy.BUTTON_BUSY, RecoveryCopy.USE_PASSPHRASE)) compose.onNodeWithText(button).assertIsNotEnabled()
        resetting = true
        for (field in listOf(RecoveryCopy.NEW_PASSPHRASE, RecoveryCopy.CONFIRM)) compose.onNodeWithContentDescription(field).performTextInput("fake secret")
        compose.onNodeWithContentDescription(RecoveryCopy.CONFIRM).performImeAction()
        for (button in listOf(RecoveryCopy.SAVE_BUSY, RecoveryCopy.CANCEL)) compose.onNodeWithText(button).assertIsNotEnabled()
    }

    // The whole way through

    @Test
    fun `recovery key, back, wrong key, new passphrase, and only then the notes`() {
        val session = appSession(RecoveryVector.account)
        val library = library(session, RecoveryVector.account)
        lateinit var back: OnBackPressedDispatcher
        lateinit var window: Window
        compose.setContent {
            back = checkNotNull(LocalOnBackPressedDispatcherOwner.current).onBackPressedDispatcher
            window = checkNotNull(LocalActivity.current).window
            YidhanTheme(false) { SessionRoot(session, library, tools(library)) }
        }
        compose.onNodeWithContentDescription(SignInCopy.EMAIL).performTextInput("a@example.test")
        compose.onNodeWithContentDescription(SignInCopy.PASSWORD).performTextInput("fake-password")
        compose.onNodeWithText(SignInCopy.BUTTON).performClick()
        waitFor(UnlockCopy.BODY_WITH_RECOVERY_KEY)

        fun assertNoNotesAndSecure() {
            assertNull(session.keyHolder.keys)
            assertEquals(LibraryState.Idle, library.state.value)
            assertEquals(0, pulls)
            compose.onAllNodesWithText("fake note", substring = true).assertCountEquals(0)
            assertTrue(window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE != 0)
        }
        fun enter(recoveryKey: String, then: String) {
            recoveryKeyField.performTextInput(recoveryKey)
            recoveryKeyField.performImeAction()
            waitFor(then)
        }
        compose.onNodeWithText(UnlockCopy.USE_RECOVERY_KEY).performClick()
        compose.runOnIdle { back.onBackPressed() }
        passphraseField.assertIsDisplayed()
        compose.onNodeWithText(UnlockCopy.USE_RECOVERY_KEY).performClick()
        enter(RecoveryVector.replacedKeyText, RecoveryCopy.WRONG_KEY)
        assertNoNotesAndSecure()
        enter(RecoveryVector.recoveryKeyText, RecoveryCopy.RESET_TITLE)
        assertNoNotesAndSecure()

        // Back is Cancel: the keys are dropped and nothing opens.
        compose.runOnIdle { back.onBackPressed() }
        passphraseField.assertIsDisplayed()
        assertNull(session.keyHolder.keys)
        compose.onNodeWithText(UnlockCopy.USE_RECOVERY_KEY).performClick()
        enter(RecoveryVector.recoveryKeyText, RecoveryCopy.RESET_TITLE)

        fun save(confirmation: String, then: String) {
            compose.onNodeWithContentDescription(RecoveryCopy.NEW_PASSPHRASE).performTextInput(RecoveryVector.newPassphrase)
            compose.onNodeWithContentDescription(RecoveryCopy.CONFIRM).performTextInput(confirmation)
            compose.onNodeWithText(RecoveryCopy.SAVE).performScrollTo().performClick()
            waitFor(then)
        }
        save("Fake new passphrase 99", RecoveryCopy.MISMATCH)
        assertNoNotesAndSecure()
        save(RecoveryVector.newPassphrase, "First fake note")
        assertNotNull(session.keyHolder.keys)
    }

    @Test
    fun `sign in, wrong passphrase, unlock, auto-lock, lockout and sign out`() {
        val account = webAccount("migrated")
        val session = appSession(account)
        val library = library(session, account)
        compose.setContent { YidhanTheme(false) { SessionRoot(session, library, tools(library)) } }
        compose.onNodeWithText(SignInCopy.BUTTON).assertIsNotEnabled()
        compose.onNodeWithContentDescription(SignInCopy.EMAIL).performTextInput("a@example.test")
        compose.onNodeWithContentDescription(SignInCopy.PASSWORD).performTextInput("fake-password")
        compose.onNodeWithText(SignInCopy.BUTTON).performClick()

        fun enter(passphrase: String, then: String) {
            passphraseField.performTextInput(passphrase)
            passphraseField.performImeAction()
            waitFor(then)
        }
        enter("not the passphrase 1", UnlockCopy.wrongPassphrase(4))
        assertNull(session.keyHolder.keys)
        // The library, and a note open in the reader.
        enter(account.passphrase, "First fake note")
        compose.onNodeWithText("First fake note").performClick()
        compose.waitUntil(5_000) { compose.onAllNodesWithText("Body of First fake note").fetchSemanticsNodes().isNotEmpty() }
        val key = assertNotNull(session.keyHolder.keys)
        val lifecycle = AutoLockObserver(session, RuntimeEnvironment.getApplication())
        val owner = object : LifecycleOwner {
            override val lifecycle: Lifecycle get() = error("not used")
        }
        compose.runOnIdle { lifecycle.onStop(owner) }
        time += 1.hours
        compose.runOnIdle { lifecycle.onStart(owner) }
        assertTrue(key.isWiped)
        assertEquals(LibraryState.Idle, library.state.value)
        compose.onAllNodesWithText("fake note", substring = true).assertCountEquals(0)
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

    @Test
    fun `a search is gone after a lock, from the field and the list`() {
        val account = webAccount("migrated")
        val session = appSession(account)
        val library = library(session, account)
        compose.setContent { YidhanTheme(false) { SessionRoot(session, library, tools(library)) } }
        compose.runOnIdle { session.signIn("a@example.test", "fake-password") }
        fun unlock() {
            waitFor(UnlockCopy.BUTTON)
            passphraseField.performTextInput(account.passphrase)
            passphraseField.performImeAction()
            waitFor("First fake note")
        }
        unlock()
        compose.onNodeWithContentDescription(SearchCopy.PROMPT).performTextInput("second")
        compose.waitUntil(5_000) { compose.onAllNodesWithText("First fake note").fetchSemanticsNodes().isEmpty() }
        compose.runOnIdle { session.lock() }
        assertEquals(SearchState(), library.search.state.value)
        compose.onAllNodesWithText("second", substring = true, ignoreCase = true).assertCountEquals(0)
        unlock()
        compose.onNodeWithText("Second fake note").assertIsDisplayed()
        compose.onAllNodesWithText("second").assertCountEquals(0)
    }

    @Test
    fun `a lock with settings open, and a file being picked, drops the export and closes settings`() {
        val account = webAccount("migrated")
        val session = appSession(account)
        val library = library(session, account)
        val tools = tools(library)
        lateinit var activity: ComponentActivity
        compose.setContent {
            activity = LocalActivity.current as ComponentActivity
            YidhanTheme(false) { SessionRoot(session, library, tools) }
        }
        fun unlock() {
            passphraseField.performTextInput(account.passphrase)
            passphraseField.performImeAction()
            waitFor("First fake note")
        }
        compose.onNodeWithContentDescription(SignInCopy.EMAIL).performTextInput("a@example.test")
        compose.onNodeWithContentDescription(SignInCopy.PASSWORD).performTextInput("fake-password")
        compose.onNodeWithText(SignInCopy.BUTTON).performClick()
        waitFor(UnlockCopy.BUTTON)
        unlock()

        // The List view is kept for the account.
        compose.onNodeWithContentDescription(SettingsCopy.viewLabel(LibraryViewChoice.CARDS)).performClick()
        compose.onNodeWithText(LibraryViewChoice.LIST.label).performClick()
        assertEquals("list", stored["yidhan-${account.userId}-library-view"])

        compose.onNodeWithContentDescription(LibraryCopy.MENU).performClick()
        compose.onNodeWithText(SettingsCopy.TITLE).performClick()
        compose.onNodeWithText(ExportCopy.action(ExportFormat.JSON)).performScrollTo().performClick()
        waitFor(ExportCopy.SAVE)
        compose.onNodeWithText(ExportCopy.SAVE).performScrollTo().performClick()
        val asked = shadowOf(activity).nextStartedActivityForResult.intent
        assertEquals(Intent.ACTION_CREATE_DOCUMENT, asked.action)
        assertTrue(checkNotNull(asked.getStringExtra(Intent.EXTRA_TITLE)).startsWith("yidhan-backup-"))
        assertEquals("application/json", asked.type)
        assertIs<ExportState.Ready>(tools.exports.state.value)

        compose.runOnIdle { session.lock() }
        assertEquals(ExportState.Idle, tools.exports.state.value)
        passphraseField.assertIsDisplayed()
        unlock()
        compose.onAllNodesWithText(SettingsCopy.APPEARANCE).assertCountEquals(0)
        compose.onNodeWithContentDescription(SettingsCopy.viewLabel(LibraryViewChoice.LIST)).assertIsDisplayed()

        // Back closes settings, and lets a finished export go.
        compose.onNodeWithContentDescription(LibraryCopy.MENU).performClick()
        compose.onNodeWithText(SettingsCopy.TITLE).performClick()
        compose.onNodeWithText(ExportCopy.action(ExportFormat.MARKDOWN)).performScrollTo().performClick()
        waitFor(ExportCopy.SAVE)
        compose.onNodeWithText(ExportCopy.SAVE).performScrollTo().performClick()
        val markdown = shadowOf(activity).nextStartedActivityForResult.intent
        assertEquals("text/markdown", markdown.type)
        assertTrue(checkNotNull(markdown.getStringExtra(Intent.EXTRA_TITLE)).endsWith(".md"))
        compose.runOnIdle { activity.onBackPressedDispatcher.onBackPressed() }
        compose.onNodeWithText("First fake note").assertIsDisplayed()
        assertEquals(ExportState.Idle, tools.exports.state.value)
    }

    @Test
    @Config(sdk = [35])
    fun `every session sample draws in light and dark`() = compose.drawSamples(sessionSamples, "session-gallery")
}
