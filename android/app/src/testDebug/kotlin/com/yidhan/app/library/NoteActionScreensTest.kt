package com.yidhan.app.library

import android.content.ClipDescription
import android.content.ClipboardManager
import android.graphics.Bitmap
import android.view.View
import android.view.ViewGroup
import androidx.activity.ComponentActivity
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isDialog
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.isToggleable
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.performTouchInput
import androidx.test.platform.app.InstrumentationRegistry
import com.yidhan.app.editor.Keyboard
import com.yidhan.app.editor.NoteEditText
import com.yidhan.app.editor.NoteTitleEditText
import com.yidhan.app.session.SessionRoot
import com.yidhan.app.session.testTools
import com.yidhan.app.theme.YidhanTheme
import com.yidhan.core.conflict.ConflictCopy
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.NoteValidation
import com.yidhan.core.crypto.uuid
import com.yidhan.core.editor.NoteSaveCopy
import com.yidhan.core.library.LibraryCopy
import com.yidhan.core.library.NoteActionCopy
import com.yidhan.core.library.PulledRows
import com.yidhan.core.library.ServerNoteRow
import com.yidhan.core.library.ServerNoteTagRow
import com.yidhan.core.library.ServerTagRow
import com.yidhan.core.library.TagCopy
import com.yidhan.core.library.TagNameProblem
import com.yidhan.core.library.noteId
import com.yidhan.core.notehtml.ReadOnlyReason
import com.yidhan.core.search.SearchCopy
import com.yidhan.core.share.NoteShareCopy
import java.io.File
import java.time.Instant
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.cancel
import org.junit.Rule
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** Pin, tags, trash and copy in the whole app, over a store on this device and a server in memory. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], qualifiers = "w400dp-h800dp-xhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class NoteActionScreensTest {
    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private var app = EditingApp()
    private var isDark by mutableStateOf(false)
    private val work = uuid("f0000000-0000-4000-8000-000000000001")
    private val home = uuid("f0000000-0000-4000-8000-000000000002")

    @AfterTest
    fun stop() = app.scope.cancel()

    private fun show(vararg rows: ServerNoteRow) {
        rows.forEach(app.server::put)
        app.unlock()
        val tools = testTools(app.library, notes = app.notes)
        compose.setContent { YidhanTheme(isDark) { SessionRoot(app.session, app.library, tools) } }
        compose.waitForIdle()
    }

    private inline fun <reified V : View> find(view: View = compose.activity.window.decorView): V? = views(view).filterIsInstance<V>().firstOrNull()
    private fun views(view: View): Sequence<View> = sequence {
        yield(view)
        if (view is ViewGroup) for (i in 0 until view.childCount) yieldAll(views(view.getChildAt(i)))
    }

    private fun waitFor(isDone: () -> Boolean) = compose.waitUntil(20_000) { isDone() }
    private fun isShown(text: String) = compose.onAllNodesWithText(text, substring = true).fetchSemanticsNodes().isNotEmpty()
    private fun tap(text: String) = compose.onNodeWithText(text).performClick()
    private fun press(label: String) = compose.onNodeWithContentDescription(label).performClick()
    private fun hold(text: String) = compose.onNodeWithText(text).performTouchInput { longClick() }
    private fun gone(text: String) = compose.onAllNodesWithText(text).assertCountEquals(0)
    private val name get() = compose.onNode(hasSetTextAction() and hasAnyAncestor(isDialog()))

    /** One of the tag row. */
    private fun word(text: String) = compose.onNode(SemanticsMatcher.keyIsDefined(SemanticsProperties.Selected) and hasText(text))

    private fun open(name: String) {
        tap(name)
        waitFor { find<NoteEditText>() != null }
    }

    private fun type(words: String) = compose.runOnIdle {
        val editor = checkNotNull(find<NoteEditText>())
        editor.requestFocus()
        editor.setSelection(editor.length())
        Keyboard(editor).commit(words)
    }

    private fun stored(id: LowercaseUuid = noteId(1)) = app.stored { it.note(id)!! }

    // Where there is nothing to change

    @Test
    fun `a real account sees no control that writes, and its tag filter only filters`() {
        app = EditingApp(mayEdit = false)
        val (one, two) = app.rows.two().notes
        app.readOnly = { PulledRows(listOf(one, two), listOf(ServerTagRow("w", "Work"), ServerTagRow("u", "Unused")), listOf(ServerNoteTagRow(two.id.value, "w"))) }
        show()
        word("Work").performClick().assertIsSelected()
        gone("First fake note")
        gone("Unused")
        word(TagCopy.ALL_NOTES).performClick()
        val canHold = SemanticsMatcher.keyIsDefined(SemanticsActions.OnLongClick)
        compose.onAllNodes(canHold and !hasSetTextAction()).assertCountEquals(0)
        compose.onAllNodesWithContentDescription(TagCopy.NEW).assertCountEquals(0)
        press(LibraryCopy.MENU)
        compose.onNodeWithText(LibraryCopy.LOCK_NOW).assertIsDisplayed()
        gone(NoteActionCopy.FADED)
        compose.runOnUiThread { compose.activity.onBackPressedDispatcher.onBackPressed() }
        tap("First fake note")
        waitFor { isShown("Body of First fake note") }
        compose.onAllNodesWithContentDescription(NoteActionCopy.MENU).assertCountEquals(0)
        gone(TagCopy.ADD)
        // A copy writes nothing, so everyone has it.
        waitFor { compose.onAllNodesWithContentDescription(NoteShareCopy.MENU).fetchSemanticsNodes().isNotEmpty() }
        press(NoteShareCopy.MENU)
        tap(NoteShareCopy.COPY)
        compose.runOnIdle { assertEquals("First fake note\n\nBody of First fake note", clipboard.primaryClip!!.getItemAt(0).text) }
    }

    private val clipboard get() = compose.activity.getSystemService(ClipboardManager::class.java)

    @Test
    fun `a locked note has no menu, and a new one has none until it is stored`() {
        show(app.rows.corrupted(1), app.rows.note(2, "Two"))
        hold(LibraryCopy.LOCKED_TITLE)
        gone(NoteActionCopy.PIN)
        press(LibraryCopy.NEW_NOTE)
        waitFor { find<NoteEditText>() != null }
        compose.waitForIdle()
        compose.onAllNodesWithContentDescription(NoteActionCopy.MENU).assertCountEquals(0)
        gone(TagCopy.ADD)
        type("Hello")
        waitFor { isShown(TagCopy.ADD) }
        press(NoteActionCopy.MENU)
        tap(NoteActionCopy.PIN)
        press(LibraryCopy.BACK)
        compose.onNodeWithContentDescription(LibraryCopy.PINNED).assertIsDisplayed()
        compose.onNodeWithText("Hello").assertIsDisplayed()
    }

    @Test
    fun `delete keeps a note open whose words cannot be saved, and says why`() {
        show(app.rows.note(1, "One", "<p>a</p>"))
        open("One")
        type("b")
        compose.runOnIdle { find<NoteTitleEditText>()!!.setText("x".repeat(NoteValidation.MAX_TITLE_LENGTH + 1)) }
        press(NoteActionCopy.MENU)
        tap(NoteActionCopy.DELETE)
        waitFor { isShown(NoteSaveCopy.RETRY) }
        compose.runOnIdle { assertEquals("ab", find<NoteEditText>()!!.text.toString()) }
        assertNull(stored().deletedAt)
        gone(NoteActionCopy.MOVED)
    }

    // The list

    @Test
    fun `a long press pins and deletes, Undo brings the note back, also when it was the last one`() {
        show(app.rows.note(1, "One"))
        hold("One")
        assertNull(app.shown.open)
        tap(NoteActionCopy.PIN)
        compose.onNodeWithContentDescription(LibraryCopy.PINNED).assertIsDisplayed()
        hold("One")
        compose.onNodeWithText(NoteActionCopy.UNPIN).assertIsDisplayed()
        tap(NoteActionCopy.DELETE)
        gone("One")
        compose.onNodeWithText(LibraryCopy.EMPTY_TITLE).assertIsDisplayed()
        tap(NoteActionCopy.UNDO)
        compose.onNodeWithText("One").assertIsDisplayed()
        compose.onNodeWithText(NoteActionCopy.RESTORED).assertIsDisplayed()
        // The line goes by itself.
        compose.mainClock.advanceTimeBy(5_000)
        gone(NoteActionCopy.RESTORED)
        waitFor { app.waiting == 0L }
        assertNull(app.server.notes.getValue(noteId(1)).deletedAt)
        assertTrue(app.server.notes.getValue(noteId(1)).pinned)
    }

    @Test
    fun `the tag row filters, says what it searched, and searches all notes with the same words`() {
        app.server.putTag(work, "Work", noteId(1))
        app.server.putTag(home, "Home")
        show(app.rows.note(1, "Garden"), app.rows.note(2, "Sundial"))
        word(TagCopy.ALL_NOTES).assertIsSelected()
        word("Work").performClick().assertIsSelected()
        gone("Sundial")
        compose.onNode(hasSetTextAction()).performTextInput("sundial")
        waitFor { isShown("Nothing in Work matches “sundial”.") }
        tap(TagCopy.SEARCH_ALL)
        waitFor { isShown("Body of Sundial") }
        gone("Garden")
        press(SearchCopy.CLEAR)
        compose.onNodeWithText("Garden").assertIsDisplayed()
        // A tag with no notes, without a search.
        word("Home").performClick()
        compose.onNodeWithText(SearchCopy.NO_MATCHES).assertIsDisplayed()
        gone(SearchCopy.CLEAR)
        compose.onAllNodesWithText(TagCopy.ALL_NOTES).assertCountEquals(2)
        word(TagCopy.ALL_NOTES).performClick()
        compose.onNodeWithText("Garden").assertIsDisplayed()
    }

    @Test
    fun `a tag is made, renamed and deleted from the tag row`() {
        show(app.rows.note(1, "One"))
        press(TagCopy.NEW)
        compose.onNodeWithText(TagCopy.CREATE).performClick()
        compose.onNodeWithText(TagCopy.problem(TagNameProblem.EMPTY)).assertIsDisplayed()
        name.performTextInput("Work")
        gone(TagCopy.problem(TagNameProblem.EMPTY))
        tap(TagCopy.CREATE)
        gone(TagCopy.CREATE)
        waitFor { app.server.tags.size == 1 }
        hold("Work")
        name.performTextReplacement("Home")
        tap(TagCopy.SAVE)
        gone("Work")
        hold("Home")
        tap(TagCopy.DELETE)
        gone("Home")
        waitFor { app.server.tags.isEmpty() }
    }

    // The note

    @Test
    fun `a note is tagged from its screen while it is written, and fades from there with its words`() {
        app.server.putTag(work, "Work")
        show(app.rows.note(1, "One", "<p>a</p>"), app.rows.note(2, "Two"))
        open("One")
        type("b")
        tap(TagCopy.ADD)
        compose.onNode(isToggleable() and hasText("Work")).assertIsOff().performClick().assertIsOn()
        tap(TagCopy.CREATE_NEW)
        name.performTextInput("Home")
        tap(TagCopy.CREATE)
        compose.onNode(isToggleable() and hasText("Home")).assertIsOn().performClick().assertIsOff().performClick()
        tap(TagCopy.DONE)
        compose.onNodeWithText("Home · Work").assertIsDisplayed()
        compose.runOnIdle { assertEquals("ab", find<NoteEditText>()!!.text.toString()) }
        press(NoteActionCopy.MENU)
        tap(NoteActionCopy.DELETE)
        waitFor { find<NoteEditText>() == null }
        gone("One")
        compose.onNodeWithText(NoteActionCopy.MOVED).assertIsDisplayed()
        waitFor { app.server.notes.getValue(noteId(1)).deletedAt != null && app.waiting == 0L }
        assertEquals(2, app.server.links.size)
    }

    @Test
    fun `the picker follows a tag another device deletes, and goes with the note`() {
        app.server.putTag(work, "Work")
        show(app.rows.note(1, "One", "<p>a</p>"), app.rows.note(2, "Two"))
        open("One")
        tap(TagCopy.ADD)
        app.server.dropTag(work)
        app.wait { app.library.load().join() }
        gone("Work")
        compose.onNodeWithText(TagCopy.NONE).assertIsDisplayed()
        app.server.notes.remove(noteId(1))
        app.wait { app.library.load().join() }
        waitFor { find<NoteEditText>() == null && isShown("Two") }
        gone(TagCopy.CREATE_NEW)
    }

    @Test
    fun `a note the editor cannot open can still be pinned, tagged and deleted, and is copied whole`() {
        show(app.rows.note(1, "Quoted", "<p>see <a href=\"file:///a\">this</a></p><blockquote><p>q</p></blockquote>"))
        tap("Quoted")
        waitFor { isShown(LibraryCopy.editOnWeb(ReadOnlyReason.LINK)) }
        waitFor { compose.onAllNodesWithContentDescription(NoteShareCopy.MENU).fetchSemanticsNodes().isNotEmpty() }
        press(NoteShareCopy.MENU)
        tap(NoteShareCopy.COPY)
        compose.runOnIdle {
            assertEquals("Quoted\n\nsee this\n> q", clipboard.primaryClip!!.getItemAt(0).text)
            assertNull(clipboard.primaryClipDescription!!.extras)
            assertTrue(clipboard.primaryClipDescription!!.hasMimeType(ClipDescription.MIMETYPE_TEXT_PLAIN))
        }
        val words = stored().encryptedPayload
        press(NoteActionCopy.MENU)
        tap(NoteActionCopy.PIN)
        compose.waitForIdle()
        press(NoteActionCopy.MENU)
        compose.onNodeWithText(NoteActionCopy.UNPIN).assertIsDisplayed()
        tap(NoteActionCopy.DELETE)
        waitFor { app.shown.open == null }
        assertNotNull(stored().deletedAt)
        assertEquals(words, stored().encryptedPayload)
    }

    @Test
    fun `a copy from the editor has the words on screen, also those not saved`() {
        show(app.rows.note(1, "One", "<ul><li><p>a  b</p></li></ul><p></p>"))
        open("One")
        app.server.isDown = true
        type("c")
        press(NoteShareCopy.MENU)
        tap(NoteShareCopy.COPY)
        compose.runOnIdle { assertEquals("One\n\n• a  b\nc", clipboard.primaryClip!!.getItemAt(0).text) }
    }

    // Faded notes

    private fun openFaded() {
        press(LibraryCopy.MENU)
        tap(NoteActionCopy.FADED)
    }

    @Test
    fun `Faded notes restores and deletes, asks before it deletes, and goes back to the library`() {
        val at = Instant.now().minusSeconds(86_400).toString()
        show(app.rows.note(1, "One", deletedAt = at), app.rows.note(2, "Two", deletedAt = at), app.rows.corrupted(3).copy(deletedAt = at), app.rows.note(4, "Four"))
        openFaded()
        waitFor { isShown("Two") }
        compose.onNodeWithText(LibraryCopy.LOCKED_TITLE).assertIsDisplayed()
        compose.onAllNodesWithText("Deleted in 29 days").assertCountEquals(3)
        // The first of the three is note 1: they went at the same time.
        compose.onAllNodesWithText(NoteActionCopy.DELETE_FOREVER).onFirst().performClick()
        tap(NoteActionCopy.CANCEL)
        assertNotNull(stored().deletedAt)
        compose.onAllNodesWithText(NoteActionCopy.RESTORE).onFirst().performClick()
        waitFor { !isShown("One") }
        assertNull(stored().deletedAt)
        tap(NoteActionCopy.DELETE_ALL)
        compose.onNodeWithText(NoteActionCopy.deleteAllBody(2)).assertIsDisplayed()
        compose.onNode(hasText(NoteActionCopy.DELETE_ALL) and hasAnyAncestor(isDialog())).performClick()
        waitFor { isShown(NoteActionCopy.FADED_EMPTY_TITLE) }
        gone(NoteActionCopy.DELETE_ALL)
        compose.runOnUiThread { compose.activity.onBackPressedDispatcher.onBackPressed() }
        compose.onNodeWithText("One").assertIsDisplayed()
        compose.onNodeWithText("Four").assertIsDisplayed()
        waitFor { app.server.notes.keys.toSet() == setOf(noteId(1), noteId(4)) }
    }

    @Test
    fun `deleting a faded note in conflict opens the conflict over the trash`() {
        val row = app.rows.note(1, "One", "<p>a</p>")
        show(row)
        app.goOnline(false)
        app.save(1, "Mine")
        app.notes.actions.moveToTrash(noteId(1))
        app.server.put(app.rows.note(1, "Theirs"))
        app.goOnline(true)
        app.wait { app.notes.refresh() }
        waitFor { isShown(ConflictCopy.TITLE) }
        compose.onNodeWithText(ConflictCopy.NOT_NOW).performScrollTo().performClick()
        waitFor { !isShown(ConflictCopy.TITLE) }
        openFaded()
        waitFor { isShown("Mine") }
        tap(NoteActionCopy.DELETE_FOREVER)
        compose.onNode(hasText(NoteActionCopy.DELETE_FOREVER) and hasAnyAncestor(isDialog())).performClick()
        waitFor { isShown(ConflictCopy.TITLE) }
        gone(NoteActionCopy.FADED_INTRO)
        compose.onNodeWithText(ConflictCopy.NOT_NOW).performScrollTo().performClick()
        waitFor { isShown(NoteActionCopy.FADED_INTRO) }
        assertNotNull(stored().deletedAt)
    }

    @Test
    fun `a lock takes the trash off the screen, and the unlock opens the library`() {
        show(app.rows.note(1, "One", deletedAt = Instant.now().toString()), app.rows.note(2, "Two"))
        openFaded()
        waitFor { isShown("One") }
        compose.runOnUiThread { app.session.lock() }
        gone("One")
        assertEquals(FadedNotes.Loading, app.notes.actions.faded)
        app.unlockAgain()
        waitFor { isShown("Two") }
        gone(NoteActionCopy.FADED_INTRO)
    }

    @Test
    @Config(sdk = [35])
    fun `the new screens draw in light and dark`() {
        app.server.putTag(work, "Work", noteId(1))
        app.server.putTag(home, "Home", noteId(1), noteId(2))
        val at = Instant.now().minusSeconds(3 * 86_400).toString()
        show(app.rows.note(1, "Garden in winter"), app.rows.note(2, "Packing"), app.rows.note(3, "Old list", deletedAt = at), app.rows.corrupted(4).copy(deletedAt = at))
        fun draw(name: String) {
            for (dark in listOf(false, true)) {
                isDark = dark
                compose.waitForIdle()
                // The dialogs and menus are windows of their own.
                val image = InstrumentationRegistry.getInstrumentation().uiAutomation.takeScreenshot() ?: return
                val file = File("build/outputs/note-gallery", "$name-${if (dark) "dark" else "light"}.png").apply { parentFile!!.mkdirs() }
                file.outputStream().use { image.compress(Bitmap.CompressFormat.PNG, 100, it) }
            }
        }
        word("Home").performClick()
        draw("tag filter")
        hold("Packing")
        draw("note menu")
        tap(NoteActionCopy.DELETE)
        draw("deleted")
        open("Garden in winter")
        draw("tag line")
        tap("Home · Work")
        draw("tag picker")
        tap(TagCopy.CREATE_NEW)
        tap(TagCopy.CREATE)
        draw("new tag")
        tap(TagCopy.CANCEL)
        tap(TagCopy.DONE)
        press(LibraryCopy.BACK)
        openFaded()
        waitFor { isShown("Old list") }
        draw("faded notes")
    }
}
