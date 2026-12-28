package com.yidhan.app.library

import android.content.ClipboardManager
import android.graphics.Bitmap
import android.view.View
import android.view.ViewGroup
import androidx.activity.ComponentActivity
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertHasClickAction
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.lifecycle.Lifecycle
import com.yidhan.app.editor.Keyboard
import com.yidhan.app.editor.NoteEditText
import com.yidhan.app.editor.done
import com.yidhan.app.editor.tapBox
import com.yidhan.app.editor.task
import com.yidhan.app.editor.tl
import com.yidhan.app.editor.NoteTitleEditText
import com.yidhan.app.session.SessionRoot
import com.yidhan.app.session.testTools
import com.yidhan.app.theme.YidhanTheme
import com.yidhan.core.conflict.ConflictChoice
import com.yidhan.core.conflict.ConflictCopy
import com.yidhan.core.crypto.NoteCipher
import com.yidhan.core.crypto.NoteValidation
import com.yidhan.core.crypto.ReadNote
import com.yidhan.core.editor.EditorCommandCopy
import com.yidhan.core.editor.NoteSaveCopy
import com.yidhan.core.library.LibraryCopy
import com.yidhan.core.library.NoteActionCopy
import com.yidhan.core.library.ServerNoteRow
import com.yidhan.core.library.TagCopy
import com.yidhan.core.library.noteId
import com.yidhan.core.notehtml.HeadingLevel
import com.yidhan.core.notehtml.ReadOnlyReason
import com.yidhan.core.session.SignInCopy
import com.yidhan.core.session.SignOutCopy
import com.yidhan.core.session.UnsentWork
import com.yidhan.core.share.NoteShareCopy
import com.yidhan.core.sync.SyncLine
import com.yidhan.store.sync.queueCounts
import java.io.File
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotSame
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.cancel
import org.junit.Rule
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** The note screen in the whole app, over a store on this device and a server in memory. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], qualifiers = "w400dp-h800dp-xhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class SyncedNoteScreenTest {
    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private var app = EditingApp()
    private var isDark by mutableStateOf(false)

    /** Another number is a new composition, as after a change of the phone's settings. */
    private var composition by mutableIntStateOf(0)

    @AfterTest
    fun stop() = app.scope.cancel()

    private fun show(vararg rows: ServerNoteRow) {
        rows.forEach(app.server::put)
        app.unlock()
        val tools = testTools(app.library, notes = app.notes)
        compose.setContent { YidhanTheme(isDark) { key(composition) { SessionRoot(app.session, app.library, tools) } } }
        compose.waitForIdle()
    }

    private inline fun <reified V : View> find(view: View = compose.activity.window.decorView): V? = views(view).filterIsInstance<V>().firstOrNull()
    private fun views(view: View): Sequence<View> = sequence {
        yield(view)
        if (view is ViewGroup) for (i in 0 until view.childCount) yieldAll(views(view.getChildAt(i)))
    }

    private val editor get() = checkNotNull(find<NoteEditText>())
    private val title get() = checkNotNull(find<NoteTitleEditText>())
    private fun waitFor(isDone: () -> Boolean) = compose.waitUntil(20_000) { isDone() }
    private fun isShown(text: String) = compose.onAllNodesWithText(text, substring = true).fetchSemanticsNodes().isNotEmpty()

    private fun open(name: String) {
        compose.onNodeWithText(name).performClick()
        waitFor { find<NoteEditText>() != null }
    }

    private fun type(words: String) = compose.runOnIdle {
        editor.requestFocus()
        editor.setSelection(editor.length())
        Keyboard(editor).commit(words)
    }

    private fun back() = compose.onNodeWithContentDescription(LibraryCopy.BACK).performClick()
    private fun press(command: String) = compose.onNodeWithContentDescription(command).performScrollTo().performClick()

    // Where there is no editor

    @Test
    fun `a real account gets the reader, with no toolbar and no way to write a new note`() {
        app = EditingApp(mayEdit = false)
        show()
        compose.onAllNodesWithContentDescription(LibraryCopy.NEW_NOTE).assertCountEquals(0)
        compose.onNodeWithText("First fake note").performClick()
        waitFor { isShown("Body of First fake note") }
        assertNull(find<NoteEditText>())
        compose.onAllNodesWithContentDescription(EditorCommandCopy.BOLD).assertCountEquals(0)
        back()
        compose.onNodeWithText("Second fake note").assertIsDisplayed()
    }

    @Test
    fun `a note the editor cannot keep opens in the reader and says why, and a locked one does not open`() {
        show(app.rows.note(1, "Linked", "<p>see <a href=\"https://example.test\">this</a></p>"), app.rows.corrupted(2))
        compose.onNodeWithText("Linked").performClick()
        waitFor { isShown(LibraryCopy.editOnWeb(ReadOnlyReason.LINK)) }
        assertNull(find<NoteEditText>())
        // It comes with the note's text, which is parsed on another thread.
        waitFor { compose.onAllNodesWithContentDescription(NoteShareCopy.MENU).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithContentDescription(NoteShareCopy.MENU).assertIsDisplayed()
        back()
        compose.onNodeWithText(LibraryCopy.LOCKED_TITLE).performClick()
        compose.waitForIdle()
        assertNull(app.shown.open)
    }

    // Editing

    @Test
    fun `typed words are saved, say so, and are in the library after Back`() {
        show(app.rows.note(1, "One", "<p>a</p>"), app.rows.note(2, "Two"))
        open("One")
        compose.onNodeWithText(NoteSaveCopy.SYNCED).assertIsDisplayed()
        app.server.isDown = true
        type("bc")
        compose.runOnIdle { title.setText("Renamed") }
        compose.onAllNodesWithText(NoteSaveCopy.SYNCED).assertCountEquals(0)
        waitFor { isShown(NoteSaveCopy.SAVED_HERE) }
        // The last word goes with Back, before its save is due.
        compose.runOnIdle { Keyboard(editor).run { editor.setSelection(editor.length()); compose("d") } }
        compose.runOnUiThread { compose.activity.onBackPressedDispatcher.onBackPressed() }
        compose.onNodeWithText("Renamed").assertIsDisplayed()
        compose.onNodeWithText("abcd").assertIsDisplayed()
        assertNull(find<NoteEditText>())
    }

    @Test
    fun `a new note opens empty, claims nothing and is stored once there are words`() {
        show(app.rows.note(1, "One"))
        compose.onNodeWithContentDescription(LibraryCopy.NEW_NOTE).performClick()
        waitFor { find<NoteEditText>() != null }
        compose.waitForIdle()
        assertTrue(title.isFocused)
        compose.onAllNodesWithText(NoteSaveCopy.SAVED_HERE).assertCountEquals(0)
        back()
        assertEquals(1, app.shown.notes.size)
        compose.onNodeWithContentDescription(LibraryCopy.NEW_NOTE).performClick()
        waitFor { find<NoteEditText>() != null }
        type("Hello")
        waitFor { isShown(NoteSaveCopy.SYNCED) }
        back()
        compose.onNodeWithText("Hello").assertIsDisplayed()
        assertEquals(1, app.server.writes.size)
    }

    /** Where the title and the body are on screen. */
    private fun places() = listOf(title, editor).map { field -> IntArray(2).also(field::getLocationInWindow).toList() }

    private fun staysAtFirstSave() {
        show(app.rows.note(1, "One"))
        compose.onNodeWithContentDescription(LibraryCopy.NEW_NOTE).performClick()
        waitFor { find<NoteEditText>() != null }
        compose.waitForIdle()
        val before = places()
        // A note that is stored nowhere cannot have a tag, and nothing on screen says that it can.
        compose.onAllNodesWithText(TagCopy.ADD).assertCountEquals(0)
        compose.onAllNodesWithContentDescription(NoteActionCopy.MENU).assertCountEquals(0)
        type("Hello")
        waitFor { isShown(NoteSaveCopy.SYNCED) }
        compose.onNodeWithText(TagCopy.ADD).assertIsDisplayed().assertHasClickAction()
        assertEquals(before, places())
        // Nor does more typing move them.
        type(" again")
        waitFor { app.server.writes.size == 2 && isShown(NoteSaveCopy.SYNCED) }
        assertEquals(before, places())
    }

    @Test
    fun `the title and the body of a new note stay in place at its first save`() = staysAtFirstSave()

    @Test
    @Config(sdk = [28, 35], fontScale = 2f)
    fun `they stay in place in large text too`() = staysAtFirstSave()

    @Test
    fun `the toolbar follows the caret and formats the note`() {
        show(app.rows.note(1, "One", "<p>plain</p><ul><li><p>first</p></li><li><p><strong>second</strong></p></li></ul>"))
        open("One")
        fun command(name: String) = compose.onNodeWithContentDescription(name)
        compose.runOnIdle { editor.setSelection(2) }
        command(EditorCommandCopy.PARAGRAPH).assertIsOn()
        command(EditorCommandCopy.BULLET_LIST).assertIsOff()
        command(EditorCommandCopy.INDENT).assertIsNotEnabled()
        command(EditorCommandCopy.OUTDENT).assertIsNotEnabled()
        command(EditorCommandCopy.UNDO).assertIsNotEnabled()
        compose.runOnIdle { editor.setSelection(8) }
        command(EditorCommandCopy.BULLET_LIST).assertIsOn()
        // The first item has nothing to go under.
        command(EditorCommandCopy.INDENT).assertIsNotEnabled()
        command(EditorCommandCopy.OUTDENT).assertIsEnabled()
        compose.runOnIdle { editor.setSelection(editor.length()) }
        command(EditorCommandCopy.BOLD).assertIsOn()
        press(EditorCommandCopy.INDENT)
        compose.runOnIdle { editor.setSelection(0, 5) }
        press(EditorCommandCopy.heading(HeadingLevel.TWO))
        press(EditorCommandCopy.ITALIC)
        val edited = "<h2><em>plain</em></h2>${tl(task("first", lists = tl(done("<strong>second</strong>"))))}<p></p>"
        compose.runOnIdle { editor.setSelection(8) }
        press(EditorCommandCopy.CHECKLIST)
        command(EditorCommandCopy.CHECKLIST).assertIsOn()
        command(EditorCommandCopy.BULLET_LIST).assertIsOff()
        command(EditorCommandCopy.OUTDENT).assertIsEnabled()
        compose.runOnIdle { editor.tapBox(12) }
        compose.runOnIdle { assertEquals(edited, editor.html()) }
        press(EditorCommandCopy.UNDO)
        press(EditorCommandCopy.REDO)
        compose.runOnIdle { assertEquals(edited, editor.html()) }
        waitFor { isShown(NoteSaveCopy.SYNCED) }
    }

    // Leaving with words that are not saved

    private fun failToSave() {
        compose.runOnIdle { title.setText("x".repeat(NoteValidation.MAX_TITLE_LENGTH + 1)) }
        waitFor { isShown(NoteSaveCopy.RETRY) }
    }

    @Test
    fun `leaving with words that are not saved asks first, and Stay keeps the note working`() {
        show(app.rows.note(1, "One", "<p>a</p>"))
        open("One")
        type("b")
        failToSave()
        back()
        compose.onNodeWithText(NoteSaveCopy.LEAVE_TITLE).assertIsDisplayed()
        compose.onNodeWithText(NoteSaveCopy.STAY).performClick()
        compose.onAllNodesWithText(NoteSaveCopy.LEAVE_TITLE).assertCountEquals(0)
        assertEquals("ab", editor.text.toString())
        compose.runOnIdle { title.setText("Short") }
        waitFor { isShown(NoteSaveCopy.SYNCED) }
        compose.onAllNodesWithText(NoteSaveCopy.RETRY).assertCountEquals(0)
        back()
        compose.onNodeWithText("Short").assertIsDisplayed()
    }

    @Test
    fun `leaving without saving gives the words up, and Copy and leave takes them along`() {
        show(app.rows.note(1, "One", "<p>a</p>"))
        for (way in listOf(NoteSaveCopy.LEAVE_ANYWAY, NoteSaveCopy.LEAVE_COPY)) {
            open("One")
            type("b")
            failToSave()
            back()
            compose.onNodeWithText(way).performClick()
            compose.onNodeWithText("One").assertIsDisplayed()
            compose.waitForIdle()
            assertEquals(emptyList(), app.server.writes)
        }
        val clipboard = compose.activity.getSystemService(ClipboardManager::class.java)
        assertTrue(clipboard.primaryClip!!.getItemAt(0).text.endsWith("\n\nab"))
        open("One")
        assertEquals("a", editor.text.toString())
    }

    @Test
    fun `a note's screen that stops asks for the background send at once, if something waits`() {
        show(app.rows.note(1, "One", "<p>a</p>"))
        open("One")
        compose.activityRule.scenario.moveToState(Lifecycle.State.CREATED)
        assertEquals(false, app.sends.isScheduled)
        compose.activityRule.scenario.moveToState(Lifecycle.State.RESUMED)
        app.server.isDown = true
        type("b")
        // The app can be ended before `leaveFront`, which comes 700 ms later.
        compose.activityRule.scenario.moveToState(Lifecycle.State.CREATED)
        assertEquals(1L, app.waiting)
        assertEquals(true, app.sends.isScheduled)
    }

    @Test
    fun `blocked changes show in the note and in the library, and Retry there sends them`() {
        show(app.rows.note(1, "One", "<p>a</p>"))
        open("One")
        app.server.fails = 403
        type("b")
        waitFor { isShown("1 change blocked") }
        compose.onAllNodesWithText(NoteSaveCopy.SYNCED).assertCountEquals(0)
        compose.onNodeWithText(SyncLine.RETRY).performClick()
        waitFor { isShown(SyncLine.RETRY) && app.stored { it.queueCounts() }.blocked == 1L }
        back()
        waitFor { find<NoteEditText>() == null }
        compose.onNodeWithText(SyncLine.RETRY).assertIsDisplayed()
        app.server.fails = null
        compose.onNodeWithText(SyncLine.RETRY).performClick()
        waitFor { !isShown("blocked") }
        assertEquals("<p>ab</p>", text(app.server.notes.getValue(noteId(1))))
    }

    private fun text(row: ServerNoteRow) = (NoteCipher.read(row.fields, row.id, app.account.userId, app.account.master()) as ReadNote.Opened).text.content

    @Test
    fun `a new composition keeps words that are saved and words that are not`() {
        show(app.rows.note(1, "One", "<p>a</p>"))
        open("One")
        type("b")
        val first = editor
        composition++
        waitFor { find<NoteEditText>().let { it != null && it !== first } }
        assertNotSame(first, editor)
        assertEquals("ab", editor.text.toString())
        type("c")
        failToSave()
        val second = editor
        composition++
        waitFor { find<NoteEditText>().let { it != null && it !== second } }
        compose.waitForIdle()
        assertEquals("abc", editor.text.toString())
        assertEquals(NoteValidation.MAX_TITLE_LENGTH + 1, title.title.length)
        waitFor { isShown(NoteSaveCopy.RETRY) }
    }

    @Test
    fun `a lock takes the note away, and the words it could not save open again after the unlock`() {
        show(app.rows.note(1, "One", "<p>a</p>"))
        open("One")
        type("b")
        failToSave()
        back()
        val left = editor
        compose.runOnUiThread { app.session.lock() }
        compose.waitForIdle()
        assertEquals("", left.text.toString())
        assertNull(find<NoteEditText>())
        compose.onAllNodesWithText(NoteSaveCopy.LEAVE_TITLE).assertCountEquals(0)
        app.unlockAgain()
        waitFor { find<NoteEditText>()?.text?.toString() == "ab" }
        waitFor { isShown(NoteSaveCopy.RETRY) }
    }

    @Test
    fun `a note deleted on another device closes, and its row leaves the library`() {
        show(app.rows.note(1, "One", "<p>a</p>"), app.rows.note(2, "Two"))
        open("One")
        app.server.notes.remove(noteId(1))
        app.wait { app.library.load().join() }
        waitFor { find<NoteEditText>() == null && isShown("Two") }
        compose.onAllNodesWithText("One").assertCountEquals(0)
    }

    @Test
    fun `a note changed on two devices asks which version, opens that one again and keeps the other as a copy`() {
        show(app.rows.note(1, "One", "<p>a</p>"))
        open("One")
        type("b")
        app.server.put(app.rows.note(1, "One", "<p>theirs</p>"))
        app.wait { app.library.load().join() }
        waitFor { isShown(ConflictCopy.TITLE) }
        assertNull(find<NoteEditText>())
        // "Not now" leaves both, and opening the note asks again.
        compose.onNodeWithText(ConflictCopy.NOT_NOW).performScrollTo().performClick()
        waitFor { !isShown(ConflictCopy.TITLE) }
        // No sync brings it back, but the reader's own refresh does.
        app.wait { app.library.load().join() }
        compose.waitForIdle()
        compose.onAllNodesWithText(ConflictCopy.TITLE).assertCountEquals(0)
        compose.onNodeWithContentDescription(LibraryCopy.MENU).performClick()
        compose.onNodeWithText(LibraryCopy.REFRESH).performClick()
        waitFor { isShown(ConflictCopy.TITLE) }
        compose.onNodeWithText(ConflictCopy.NOT_NOW).performScrollTo().performClick()
        waitFor { !isShown(ConflictCopy.TITLE) }
        compose.onNodeWithText("One").performClick()
        waitFor { isShown(ConflictCopy.TITLE) }
        compose.onNodeWithContentDescription(ConflictCopy.button(ConflictChoice.LOCAL, isDeletedElsewhere = false).spoken).performScrollTo().performClick()
        waitFor { find<NoteEditText>()?.text?.toString() == "ab" && isShown(NoteSaveCopy.SYNCED) }
        waitFor { app.server.notes.size == 2 }
        back()
        waitFor { isShown("theirs") }
        assertEquals(2, app.shown.notes.size)
    }

    @Test
    @Config(sdk = [35])
    fun `the note screen draws in light and dark`() {
        val body = "<h2>Later</h2><p>Move the pots in <strong>before</strong> the first frost.</p><ul><li><p>Lemon tree</p></li><li><p>Rosemary</p></li></ul><p>Cut back the vine.</p>"
        show(app.rows.note(1, "Garden in winter", body), app.rows.note(2, "Linked", "<p>see <a href=\"https://example.test\">this</a></p>"))
        fun draw(name: String) {
            for (dark in listOf(false, true)) {
                isDark = dark
                compose.waitForIdle()
                val image = compose.onRoot().captureToImage().asAndroidBitmap()
                val file = File("build/outputs/note-gallery", "$name-${if (dark) "dark" else "light"}.png").apply { parentFile!!.mkdirs() }
                file.outputStream().use { image.compress(Bitmap.CompressFormat.PNG, 100, it) }
            }
        }
        draw("library")
        open("Garden in winter")
        compose.runOnIdle { editor.setSelection(editor.text.indexOf("before") + 2) }
        draw("editor")
        failToSave()
        compose.runOnIdle { title.setText("Garden in winter".repeat(12)) }
        waitFor { isShown(NoteSaveCopy.RETRY) }
        draw("not saved")
        compose.runOnIdle { title.setText("Garden in winter") }
        waitFor { isShown(NoteSaveCopy.SYNCED) }
        back()
        compose.onNodeWithText("Linked").performClick()
        waitFor { isShown(LibraryCopy.editOnWeb(ReadOnlyReason.LINK)) }
        draw("read only")
        back()
        app.server.fails = 403
        open("Garden in winter")
        type("More.")
        waitFor { isShown(SyncLine.RETRY) }
        draw("blocked note")
        back()
        waitFor { isShown(SyncLine.RETRY) }
        draw("blocked library")
    }
}
