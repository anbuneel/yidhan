package com.yidhan.app.session

import android.content.ClipboardManager
import android.content.Intent
import androidx.activity.ComponentDialog
import androidx.activity.OnBackPressedDispatcher
import androidx.activity.compose.LocalOnBackPressedDispatcherOwner
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.filterToOne
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.isDialog
import androidx.compose.ui.test.junit4.StateRestorationTester
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performImeAction
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.yidhan.app.theme.YidhanTheme
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.export.ExportCopy
import com.yidhan.core.export.ExportFormat
import com.yidhan.core.library.Library
import com.yidhan.core.library.LibraryCopy
import com.yidhan.core.library.NotePuller
import com.yidhan.core.library.PulledRows
import com.yidhan.core.session.AccountData
import com.yidhan.core.session.AppSession
import com.yidhan.core.session.DeletionCopy
import com.yidhan.core.session.DeletionIdentity
import com.yidhan.core.session.FakeDeletion
import com.yidhan.core.session.SessionState
import com.yidhan.core.session.RecoveryKitCopy
import com.yidhan.core.session.SetupCopy
import com.yidhan.core.session.SetupState
import com.yidhan.core.session.SignInCopy
import com.yidhan.core.session.UnlockCopy
import com.yidhan.core.session.UnsentWork
import com.yidhan.core.settings.SettingsCopy
import com.yidhan.core.vault.AccountVector
import com.yidhan.core.vault.webAccount
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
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
import org.robolectric.shadows.ShadowDialog

private const val KEY = "AAAA-AAAA-AAAA-AAAA-AAAA-AAAA-AAAA-AAAA-AAAA-AAAA-AAAA-AAAA-AAAA"

/** Setup, "Letting go" and "Welcome back", on the JVM. Every secret is fake. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], qualifiers = "w400dp-h1600dp-xhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class SetupAndDeletionScreensTest {
    @get:Rule
    val compose = createComposeRule()

    private val deletion = FakeDeletion()
    private lateinit var back: OnBackPressedDispatcher
    private val clipboard get() = RuntimeEnvironment.getApplication().getSystemService(ClipboardManager::class.java)

    /** The app's session over an account in memory, signed in and on screen. */
    private fun show(account: AccountVector, notes: AccountData? = null): AppSession {
        val scope = CoroutineScope(Dispatchers.Main.immediate)
        val session = testSession(account, scope, AccountGateway(account, isRemembered = true, deletion), accountData = { notes }) { 5.seconds }
        val library = Library(session, NotePuller { PulledRows(emptyList(), emptyList(), emptyList()) }, scope)
        compose.setContent {
            back = checkNotNull(LocalOnBackPressedDispatcherOwner.current).onBackPressedDispatcher
            YidhanTheme(false) { SessionRoot(session, library, testTools(library)) }
        }
        return session
    }

    private fun waitFor(text: String) =
        compose.waitUntil(30_000) { compose.onAllNodesWithText(text).fetchSemanticsNodes().isNotEmpty() }

    private fun waitForLibrary() = waitFor(LibraryCopy.EMPTY_TITLE)

    private fun tap(text: String) = compose.onNodeWithText(text).performScrollTo().performClick()
    private fun type(label: String, text: String) = compose.onNodeWithContentDescription(label).performTextInput(text)
    private fun pressBack() = compose.runOnIdle { back.onBackPressed() }
    private fun assertNotShown(text: String) = compose.onAllNodesWithText(text).assertCountEquals(0)

    // Where it should not fire

    @Test
    fun `nothing in setup works twice while it works`() {
        var step by mutableStateOf(1)
        compose.setContent {
            YidhanTheme(false) {
                if (step == 1) {
                    SetupPassphraseScreen("a-b", null, true, { error("another") }, { error("used twice") }, { _, _ -> error("used twice") }, {})
                } else {
                    SetupConfirmKeyScreen(KEY, null, true, { error("saved twice") }, { error("left") }, { error("left") })
                }
            }
        }
        for (button in listOf(SetupCopy.PREPARING, SetupCopy.ANOTHER, SetupCopy.TYPE_OWN)) compose.onNodeWithText(button).assertIsNotEnabled()
        step = 2
        type(SetupCopy.KEY, KEY)
        compose.onNodeWithContentDescription(SetupCopy.KEY).performImeAction()
        for (button in listOf(SetupCopy.SAVING_KEY, SetupCopy.SHOW_AGAIN, SetupCopy.BACK)) compose.onNodeWithText(button).assertIsNotEnabled()
    }

    @Test
    fun `Continue waits for a passphrase that passes and matches, and Save for the whole key`() {
        val sent = mutableListOf<String>()
        var step by mutableStateOf(1)
        compose.setContent {
            YidhanTheme(false) {
                if (step == 1) {
                    SetupPassphraseScreen(null, null, false, {}, { error("no suggestion yet") }, { a, b -> sent += String(a) + "/" + String(b) }, {})
                } else {
                    SetupConfirmKeyScreen(KEY, null, false, { sent += it }, {}, null)
                }
            }
        }
        compose.onNodeWithText(SetupCopy.CONTINUE).assertIsNotEnabled()
        compose.onNodeWithText(SetupCopy.COPY).assertIsNotEnabled()
        tap(SetupCopy.TYPE_OWN)
        compose.onNodeWithText(SetupCopy.CONTINUE).assertIsNotEnabled()
        for (field in listOf(SetupCopy.PASSPHRASE, SetupCopy.CONFIRM)) type(field, "short 1")
        compose.onNodeWithText(SetupCopy.strength("Too short")).assertIsDisplayed()
        compose.onNodeWithText(SetupCopy.CONTINUE).assertIsNotEnabled()
        type(SetupCopy.PASSPHRASE, " but longer now")
        compose.onNodeWithText(SetupCopy.NOT_MATCHING_YET).assertIsDisplayed()
        compose.onNodeWithContentDescription(SetupCopy.CONFIRM).performImeAction()
        assertEquals(emptyList(), sent)
        type(SetupCopy.CONFIRM, " but longer now")
        compose.onNodeWithContentDescription(SetupCopy.CONFIRM).performImeAction()
        assertEquals(listOf("short 1 but longer now/short 1 but longer now"), sent)
        compose.onNodeWithText(SetupCopy.CONTINUE).assertIsNotEnabled()

        step = 2
        compose.onNodeWithText(SetupCopy.SAVE_KEY).assertIsNotEnabled()
        assertNotShown(SetupCopy.BACK)
        type(SetupCopy.KEY, KEY.dropLast(1))
        compose.onNodeWithText(SetupCopy.KEY_NOT_MATCHING_YET).assertIsDisplayed()
        compose.onNodeWithText(SetupCopy.SAVE_KEY).assertIsNotEnabled()
        type(SetupCopy.KEY, "a")
        compose.onNodeWithText(SetupCopy.SAVE_KEY).assertIsEnabled().performClick()
        assertEquals(2, sent.size)
        compose.onNodeWithText(SetupCopy.SAVE_KEY).assertIsNotEnabled()
    }

    @Test
    fun `nothing typed in setup or the proof is in the saved state, or stays when the app leaves the front`() {
        var step by mutableStateOf(1)
        val owner = object : LifecycleOwner {
            override val lifecycle = LifecycleRegistry(this)
        }
        compose.runOnUiThread { owner.lifecycle.currentState = Lifecycle.State.RESUMED }
        val restoration = StateRestorationTester(compose)
        restoration.setContent {
            CompositionLocalProvider(LocalLifecycleOwner provides owner) {
                YidhanTheme(false) {
                    when (step) {
                        1 -> SetupPassphraseScreen("a-b", null, false, {}, {}, { _, _ -> }, {})
                        2 -> SetupConfirmKeyScreen(KEY, null, false, { error("sent") }, {}, null)
                        else -> ReauthScreen(DeletionIdentity(null, null), false, null, false, {}, { typed -> assertEquals("", typed) }, {})
                    }
                }
            }
        }
        tap(SetupCopy.TYPE_OWN)
        for (field in listOf(SetupCopy.PASSPHRASE, SetupCopy.CONFIRM)) type(field, "fake passphrase 12")
        compose.onNodeWithText(SetupCopy.CONTINUE).assertIsEnabled()
        restoration.emulateSavedInstanceStateRestore()
        // The choice is kept, the words are not.
        compose.onNodeWithContentDescription(SetupCopy.PASSPHRASE).assertIsDisplayed()
        compose.onNodeWithText(SetupCopy.CONTINUE).assertIsNotEnabled()

        step = 2
        type(SetupCopy.KEY, KEY)
        restoration.emulateSavedInstanceStateRestore()
        compose.onNodeWithText(SetupCopy.SAVE_KEY).assertIsNotEnabled()
        type(SetupCopy.KEY, KEY)
        compose.runOnIdle { owner.lifecycle.handleLifecycleEvent(Lifecycle.Event.ON_STOP) }
        compose.onNodeWithText(SetupCopy.SAVE_KEY).assertIsNotEnabled()

        compose.runOnIdle { owner.lifecycle.currentState = Lifecycle.State.RESUMED }
        step = 3
        type(DeletionCopy.PASSWORD, "fake secret")
        compose.runOnIdle { owner.lifecycle.handleLifecycleEvent(Lifecycle.Event.ON_STOP) }
        tap(DeletionCopy.CONFIRM)
    }

    @Test
    fun `no code field shows before a code was sent, and a code is not a password`() {
        var codeSent by mutableStateOf(false)
        val calls = mutableListOf<String>()
        compose.setContent {
            YidhanTheme(false) {
                ReauthScreen(DeletionIdentity("GitHub", "a@example.test"), codeSent, null, false, { calls += "send" }, { calls += it }, {})
            }
        }
        compose.onNodeWithText(DeletionCopy.codeBody("GitHub", "a@example.test")).assertIsDisplayed()
        compose.onAllNodesWithContentDescription(DeletionCopy.CODE).assertCountEquals(0)
        assertNotShown(DeletionCopy.CONFIRM)
        tap(DeletionCopy.SEND_CODE)
        codeSent = true
        compose.waitForIdle()
        compose.onAllNodesWithContentDescription(DeletionCopy.PASSWORD).assertCountEquals(0)
        type(DeletionCopy.CODE, "123456")
        compose.onNodeWithContentDescription(DeletionCopy.CODE).performImeAction()
        assertEquals(listOf("send", "123456"), calls)
    }

    @Test
    fun `a lock on step 1 empties a typed passphrase, and asking for another suggestion does not`() {
        val session = show(webAccount("no-salt"))
        waitFor(SetupCopy.SUGGESTED_TITLE)
        tap(SetupCopy.TYPE_OWN)
        for (field in listOf(SetupCopy.PASSPHRASE, SetupCopy.CONFIRM)) type(field, "fake passphrase 12")
        compose.runOnIdle { session.setup.newSuggestion() }
        compose.onNodeWithText(SetupCopy.CONTINUE).assertIsEnabled()
        // What an auto-lock calls. The screen stays the same one.
        compose.runOnIdle { session.lock() }
        compose.onNodeWithText(SetupCopy.CONTINUE).assertIsNotEnabled()
        for (field in listOf(SetupCopy.PASSPHRASE, SetupCopy.CONFIRM)) type(field, "x")
        compose.onNodeWithText(SetupCopy.strength("Too short")).assertIsDisplayed()
        assertEquals(SessionState.Screen.SET_UP, session.state.value.screen)
    }

    // The whole way

    @Test
    fun `a new account saves six words, types two back, and gets the notes`() {
        val session = show(webAccount("no-salt"))
        waitFor(SetupCopy.SUGGESTED_TITLE)
        compose.waitUntil(5_000) { session.setup.state.value.suggestion != null }
        val suggestion = assertNotNull(session.setup.state.value.suggestion)
        tap(SetupCopy.CONTINUE)
        waitFor(SetupCopy.CHECK_TITLE)
        compose.onNodeWithText(SetupCopy.OPEN).assertIsNotEnabled()
        // System back shows the same words again.
        pressBack()
        waitFor(SetupCopy.SUGGESTED_TITLE)
        compose.onNodeWithContentDescription(SetupCopy.spokenSuggestion(suggestion)).assertIsDisplayed()
        tap(SetupCopy.CONTINUE)
        waitFor(SetupCopy.CHECK_TITLE)
        val fields = session.setup.state.value.wordPositions.map { SetupCopy.word(it) to suggestion.split("-")[it] }
        for ((label, _) in fields) type(label, "x")
        tap(SetupCopy.OPEN)
        compose.onNodeWithText(SetupCopy.WRONG_WORDS).assertIsDisplayed()
        for ((label, word) in fields) compose.onNodeWithContentDescription(label).performTextReplacement(word)
        assertNotShown(SetupCopy.WRONG_WORDS)
        assertNull(session.keyHolder.keys)
        tap(SetupCopy.OPEN)
        waitForLibrary()
        assertNotNull(session.keyHolder.keys)
        // Fewer than five notes: no reminder.
        assertNotShown(RecoveryKitCopy.REMINDER)
    }

    @Test
    fun `settings make a recovery key, and come back with it saved`() {
        val account = webAccount("migrated")
        val session = show(account)
        waitFor(UnlockCopy.TITLE)
        compose.runOnIdle { session.unlock(account.passphrase.toCharArray()) }
        waitForLibrary()
        compose.onNodeWithContentDescription(LibraryCopy.MENU).performClick()
        compose.onNodeWithText(SettingsCopy.TITLE).performClick()
        waitFor(RecoveryKitCopy.ABSENT)
        tap(RecoveryKitCopy.MAKE)
        waitFor(SetupCopy.KEY_TITLE)
        assertNotShown(SetupCopy.step(2))
        val cancelled = assertNotNull(session.recoveryKit.state.value.recoveryKey)
        pressBack()
        waitFor(RecoveryKitCopy.ABSENT)
        tap(RecoveryKitCopy.MAKE)
        waitFor(SetupCopy.KEY_TITLE)
        val key = assertNotNull(session.recoveryKit.state.value.recoveryKey)
        assertTrue(key != cancelled)
        tap(SetupCopy.SAVED)
        pressBack()
        compose.onNodeWithContentDescription(key).assertIsDisplayed()
        tap(SetupCopy.SAVED)
        type(SetupCopy.KEY, key)
        tap(SetupCopy.SAVE_KEY)
        waitFor(RecoveryKitCopy.SAVED)
        compose.onNodeWithText(RecoveryKitCopy.MAKE_NEW).assertExists()
        // A lock with the key on screen takes it away.
        tap(RecoveryKitCopy.MAKE_NEW)
        waitFor(RecoveryKitCopy.REPLACES)
        compose.runOnIdle { session.lock() }
        waitFor(UnlockCopy.TITLE)
        assertNotShown(SetupCopy.KEY_TITLE)
    }

    @Test
    fun `a passphrase of your own needs a recovery key, and only then the notes`() {
        val session = show(webAccount("no-salt"))
        waitFor(SetupCopy.SUGGESTED_TITLE)
        compose.waitUntil(5_000) { session.setup.state.value.suggestion != null }
        val suggestion = assertNotNull(session.setup.state.value.suggestion)
        compose.onNodeWithContentDescription(SetupCopy.spokenSuggestion(suggestion)).assertIsDisplayed()

        tap(SetupCopy.COPY)
        compose.onNodeWithText(SetupCopy.COPIED).assertIsDisplayed()
        val clip = assertNotNull(clipboard.primaryClip)
        assertEquals(suggestion, clip.getItemAt(0).text.toString())
        assertTrue(clip.description.extras.getBoolean("android.content.extra.IS_SENSITIVE"))

        fun continueWithOwn() {
            waitFor(SetupCopy.OWN_TITLE)
            for (field in listOf(SetupCopy.PASSPHRASE, SetupCopy.CONFIRM)) type(field, "fake passphrase 12")
            tap(SetupCopy.CONTINUE)
            waitFor(SetupCopy.KEY_TITLE)
        }
        tap(SetupCopy.TYPE_OWN)
        continueWithOwn()
        val key = assertNotNull(session.setup.state.value.recoveryKey)
        compose.onNodeWithContentDescription(key).assertIsDisplayed()
        tap(SetupCopy.SHARE)
        val chooser = shadowOf(RuntimeEnvironment.getApplication()).nextStartedActivity
        @Suppress("DEPRECATION")
        val shared = assertNotNull(chooser.getParcelableExtra<Intent>(Intent.EXTRA_INTENT))
        assertEquals(SetupCopy.kit(key), shared.getStringExtra(Intent.EXTRA_TEXT))

        // System back is Back: the key is put away, the reader's own fields return, and the next key is new.
        pressBack()
        waitFor(SetupCopy.OWN_TITLE)
        continueWithOwn()
        val next = assertNotNull(session.setup.state.value.recoveryKey)
        assertTrue(next != key)
        tap(SetupCopy.SAVED)
        // From here it shows the same key again.
        pressBack()
        compose.onNodeWithContentDescription(next).assertIsDisplayed()
        tap(SetupCopy.SAVED)
        type(SetupCopy.KEY, next)
        assertNull(session.keyHolder.keys)
        tap(SetupCopy.SAVE_KEY)
        waitForLibrary()
        assertNotNull(session.keyHolder.keys)
        assertEquals(SetupState(), session.setup.state.value)
    }

    @Test
    fun `a lock while letting go closes it and settings`() {
        val account = webAccount("migrated")
        val session = show(account)
        waitFor(UnlockCopy.TITLE)
        fun unlock() {
            type(UnlockCopy.FIELD_LABEL, account.passphrase)
            tap(UnlockCopy.BUTTON)
            waitForLibrary()
        }
        unlock()
        compose.onNodeWithContentDescription(LibraryCopy.MENU).performClick()
        compose.onNodeWithText(SettingsCopy.TITLE).performClick()
        tap(DeletionCopy.LET_GO_LINK)
        waitFor(DeletionCopy.EXPLANATION)
        compose.runOnIdle { session.lock() }
        waitFor(UnlockCopy.TITLE)
        assertNotShown(DeletionCopy.EXPLANATION)
        unlock()
        assertNotShown(SettingsCopy.APPEARANCE)
    }

    /** One note is not on the server. */
    private class UnsentNote : AccountData {
        val deletions = mutableListOf<Boolean>()
        override fun holds(userId: LowercaseUuid) = false
        override suspend fun unsentWork(userId: LowercaseUuid) = UnsentWork.Notes(1)
        override suspend fun delete(userId: LowercaseUuid, evenUnsent: Boolean) {
            deletions += evenUnsent
        }
        override fun accountSetUp() = Unit
    }

    @Test
    fun `letting go with an unsent note asks, Cancel and Back return to settings, and anyway goes on`() {
        val account = webAccount("migrated")
        val notes = UnsentNote()
        val session = show(account, notes)
        waitFor(UnlockCopy.TITLE)
        type(UnlockCopy.FIELD_LABEL, account.passphrase)
        tap(UnlockCopy.BUTTON)
        waitForLibrary()
        compose.onNodeWithContentDescription(LibraryCopy.MENU).performClick()
        compose.onNodeWithText(SettingsCopy.TITLE).performClick()
        fun ask() {
            tap(DeletionCopy.LET_GO_LINK)
            waitFor(DeletionCopy.EXPLANATION)
            tap(DeletionCopy.LET_GO)
            waitFor(DeletionCopy.UNSENT_TITLE)
            compose.onNodeWithText("1 note has changes", substring = true).assertIsDisplayed()
        }
        ask()
        compose.onAllNodesWithText(DeletionCopy.CANCEL).filterToOne(hasAnyAncestor(isDialog())).performClick()
        waitFor(SettingsCopy.APPEARANCE)
        ask()
        compose.runOnIdle { (ShadowDialog.getLatestDialog() as ComponentDialog).onBackPressedDispatcher.onBackPressed() }
        waitFor(SettingsCopy.APPEARANCE)
        assertNotShown(DeletionCopy.UNSENT_TITLE)
        assertEquals(SessionState.Screen.UNLOCKED, session.state.value.screen)
        assertNull(deletion.stored)

        ask()
        tap(DeletionCopy.LET_GO_ANYWAY)
        assertNotShown(DeletionCopy.UNSENT_TITLE)
        type(DeletionCopy.PASSWORD, FakeDeletion.PASSWORD)
        assertEquals(emptyList(), notes.deletions)
        tap(DeletionCopy.CONFIRM)
        waitFor(SignInCopy.TITLE)
        assertEquals(listOf(true), notes.deletions)
    }

    @Test
    fun `letting go asks for the password, signs out and says when, and the next sign-in can stay`() {
        val account = webAccount("migrated")
        val session = show(account)
        waitFor(UnlockCopy.TITLE)
        type(UnlockCopy.FIELD_LABEL, account.passphrase)
        tap(UnlockCopy.BUTTON)
        waitForLibrary()

        compose.onNodeWithContentDescription(LibraryCopy.MENU).performClick()
        compose.onNodeWithText(SettingsCopy.TITLE).performClick()
        tap(DeletionCopy.LET_GO_LINK)
        waitFor(DeletionCopy.EXPLANATION)
        assertNotShown(SettingsCopy.APPEARANCE)
        compose.onNodeWithText(DeletionCopy.KEEPSAKES_BODY).assertExists()
        // Back to settings, where the export is.
        pressBack()
        waitFor(ExportCopy.action(ExportFormat.JSON))
        tap(DeletionCopy.LET_GO_LINK)
        waitFor(DeletionCopy.EXPLANATION)
        tap(DeletionCopy.LET_GO)
        type(DeletionCopy.PASSWORD, "wrong")
        tap(DeletionCopy.CONFIRM)
        waitFor(DeletionCopy.WRONG_SECRET)
        assertNull(deletion.stored)
        type(DeletionCopy.PASSWORD, FakeDeletion.PASSWORD)
        tap(DeletionCopy.CONFIRM)
        waitFor(SignInCopy.TITLE)
        val farewell = DeletionCopy.farewell(DeletionCopy.date(FakeDeletion.waiting.releaseAt))
        compose.onNodeWithText(farewell).assertIsDisplayed()
        assertNull(session.keyHolder.keys)
        // It goes by itself.
        compose.mainClock.advanceTimeBy(9_000)
        compose.waitUntil(5_000) { compose.onAllNodesWithText(farewell).fetchSemanticsNodes().isEmpty() }

        type(SignInCopy.EMAIL, "a@example.test")
        type(SignInCopy.PASSWORD, "fake-password")
        tap(SignInCopy.BUTTON)
        waitFor(DeletionCopy.STAY)
        assertNotShown(UnlockCopy.TITLE)
        tap(DeletionCopy.STAY)
        waitFor(UnlockCopy.TITLE)
        assertNull(deletion.stored)
        compose.onNodeWithText(DeletionCopy.WELCOME_HOME).performClick()
        assertNotShown(DeletionCopy.WELCOME_HOME)
        assertEquals(SessionState.Screen.LOCKED, session.state.value.screen)
    }
}
