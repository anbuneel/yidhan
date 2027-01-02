package com.yidhan.app.library

import androidx.activity.ComponentActivity
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import com.yidhan.app.session.SessionRoot
import com.yidhan.app.session.testTools
import com.yidhan.app.theme.YidhanTheme
import com.yidhan.core.session.RecoveryKitCopy
import com.yidhan.core.session.SetupCopy
import com.yidhan.core.vault.webAccount
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlinx.coroutines.cancel
import org.junit.Rule
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** The library's line for an account with no recovery key, in the whole app. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], qualifiers = "w400dp-h800dp-xhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class RecoveryReminderScreenTest {
    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private var app = EditingApp()

    @AfterTest
    fun stop() = app.scope.cancel()

    private fun show(notes: Int) {
        for (number in 1..notes) app.server.put(app.rows.note(number, "Fake $number"))
        app.unlock()
        val tools = testTools(app.library, notes = app.notes)
        compose.setContent { YidhanTheme(false) { SessionRoot(app.session, app.library, tools) } }
        waitFor("Fake")
    }

    private fun waitFor(text: String) = compose.waitUntil(20_000) { compose.onAllNodesWithText(text, substring = true).fetchSemanticsNodes().isNotEmpty() }
    private fun gone() = compose.onAllNodesWithText(RecoveryKitCopy.REMINDER).assertCountEquals(0)

    @Test
    fun `four notes show no line`() {
        show(4)
        gone()
    }

    @Test
    fun `an account with a recovery key sees no line`() {
        app.scope.cancel()
        app = EditingApp(account = webAccount("migrated-with-recovery-wrap"))
        show(5)
        gone()
    }

    @Test
    fun `it opens the key, Cancel brings it back, and Not now ends it past a lock`() {
        show(5)
        waitFor(RecoveryKitCopy.REMINDER)
        compose.onNodeWithText(RecoveryKitCopy.MAKE).performClick()
        waitFor(SetupCopy.KEY_TITLE)
        compose.onNodeWithText(RecoveryKitCopy.CANCEL).performClick()
        waitFor(RecoveryKitCopy.REMINDER)
        compose.onNodeWithText(RecoveryKitCopy.NOT_NOW).performClick()
        gone()
        compose.runOnUiThread { app.session.lock() }
        app.unlock()
        waitFor("Fake")
        gone()
    }
}
