package com.yidhan.app.library

import android.view.View
import android.view.ViewGroup
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.lifecycle.Lifecycle
import com.yidhan.app.editor.Keyboard
import com.yidhan.app.editor.NoteEditText
import com.yidhan.app.session.SessionRoot
import com.yidhan.app.session.testTools
import com.yidhan.app.theme.YidhanTheme
import com.yidhan.core.crypto.NoteCipher
import com.yidhan.core.crypto.ReadNote
import com.yidhan.core.editor.NoteSaveCopy
import com.yidhan.core.library.noteId
import com.yidhan.store.fields
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertNull
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.cancel
import org.junit.Rule
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * Android can put the app on top of itself, in a second activity: when it was first opened from the
 * installer, or with `am start`. Both show the open note. When the one on top goes, the first one goes on.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], qualifiers = "w400dp-h800dp-xhdpi")
class SecondScreenTest {
    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()
    private val app = EditingApp()
    private val tools by lazy { testTools(app.library, notes = app.notes) }

    @AfterTest
    fun stop() = app.scope.cancel()

    private fun views(view: View): Sequence<View> = sequence {
        yield(view)
        if (view is ViewGroup) for (i in 0 until view.childCount) yieldAll(views(view.getChildAt(i)))
    }

    private fun editor(activity: ComponentActivity = compose.activity) = views(activity.window.decorView).filterIsInstance<NoteEditText>().firstOrNull()
    private fun isShown(text: String) = compose.onAllNodesWithText(text).fetchSemanticsNodes().isNotEmpty()

    private fun waitForEditor(activity: ComponentActivity = compose.activity, isIt: (NoteEditText) -> Boolean = { true }): NoteEditText {
        compose.waitUntil(20_000) { editor(activity)?.let(isIt) == true }
        compose.waitForIdle()
        return editor(activity)!!
    }

    private fun NoteEditText.type(words: String) {
        setSelection(length())
        Keyboard(this).commit(words)
    }

    /** What this phone has stored. */
    private val stored get() = app.stored { it.note(noteId(1)) }!!.let { row ->
        assertIs<ReadNote.Opened>(NoteCipher.read(row.fields, noteId(1), app.account.userId, app.account.master())).text.content
    }

    /** Opens the note, has a second activity on top of it that types [there], and gives the first one's editor once it is back. */
    private fun backFromSecond(there: String = ""): NoteEditText {
        app.server.put(app.rows.note(1, "One", "<p>a</p>"))
        app.unlock()
        compose.setContent { YidhanTheme(false) { SessionRoot(app.session, app.library, tools) } }
        compose.onNodeWithText("One").performClick()
        val first = waitForEditor()

        val second = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        second.get().setContent { YidhanTheme(false) { SessionRoot(app.session, app.library, tools) } }
        val top = waitForEditor(second.get())
        compose.activityRule.scenario.moveToState(Lifecycle.State.CREATED)
        compose.runOnIdle { top.type(there) }
        second.pause()
        compose.activityRule.scenario.moveToState(Lifecycle.State.RESUMED)
        second.stop().destroy()
        return waitForEditor { it !== first }
    }

    @Test
    fun `words typed after it went are not called synced while they are only here`() {
        val editor = backFromSecond()
        assertEquals(true, isShown(NoteSaveCopy.SYNCED))
        val answer = CompletableDeferred<Unit>()
        app.server.holding = answer
        compose.runOnIdle { editor.type("b") }
        compose.waitUntil(20_000) { app.waiting == 1L }
        compose.waitForIdle()
        assertEquals(false, isShown(NoteSaveCopy.SYNCED))
        assertEquals(true, isShown(NoteSaveCopy.SAVED_HERE))
        answer.complete(Unit)
        compose.waitUntil(20_000) { isShown(NoteSaveCopy.SYNCED) }
        assertEquals("<p>ab</p>", stored)
    }

    @Test
    fun `a lock and a stop save the last word typed after it went`() {
        val editor = backFromSecond()
        compose.runOnIdle { editor.type("b") }
        compose.activityRule.scenario.moveToState(Lifecycle.State.CREATED)
        assertEquals("<p>ab</p>", stored)
        compose.activityRule.scenario.moveToState(Lifecycle.State.RESUMED)
        compose.runOnIdle {
            editor.type("c")
            app.session.lock()
            // And no word stays on a screen.
            assertEquals("", editor.text.toString())
        }
        assertEquals("<p>abc</p>", stored)
        compose.waitForIdle()
        assertNull(editor())
    }

    @Test
    fun `words typed on top are in the first one after it, and are written on`() {
        val editor = backFromSecond("b")
        waitForEditor { it.text.toString() == "ab" }
        compose.runOnIdle { editor()!!.type("c") }
        compose.waitUntil(20_000) { stored == "<p>abc</p>" }
        compose.waitUntil(20_000) { isShown(NoteSaveCopy.SYNCED) }
        assertEquals(editor, editor())
    }
}
