package com.yidhan.app.editor

import android.content.ClipboardManager
import android.os.Bundle
import android.os.Looper
import android.os.Parcelable
import android.util.SparseArray
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.inputmethod.EditorInfo
import android.widget.LinearLayout
import com.yidhan.core.notehtml.NoteHtmlParser
import com.yidhan.core.session.HeldKeys
import com.yidhan.core.store.AutosaveState
import com.yidhan.core.store.RecordingNoteStore
import com.yidhan.core.store.SaveFailure
import com.yidhan.core.store.fakeKey
import com.yidhan.core.store.opened
import com.yidhan.core.store.openedNote
import com.yidhan.core.store.ownUser
import java.time.Duration
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.cancel
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** The title, the body and the state of a failed save, over the real autosaver. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], qualifiers = "w400dp-h1300dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class OpenNoteTest {
    private val scope = MainScope()
    private val store = RecordingNoteStore()
    private val saved get() = store.writes.map { it.opened().run { title to content } }
    private var keys: HeldKeys? = HeldKeys(fakeKey(), ownUser)

    @AfterTest
    fun stop() = scope.cancel()

    private fun open(html: String = "<p>body</p>", title: String = "Title"): OpenNote {
        val activity = activity()
        val open = OpenNote(activity, openedNote(html, title), EditorSelfCheck.COLORS, store, { keys }, scope)
        activity.setContentView(LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL; addView(open.title); addView(open.editor) })
        open.title.requestFocus()
        open.title.setSelection(title.length)
        return open
    }

    private fun pause(milliseconds: Long = 30_000) = shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(milliseconds))
    private fun OpenNote.failure() = failure(saver.state.value)
    private fun clipboard(open: OpenNote) = open.title.context.getSystemService(ClipboardManager::class.java)

    // Where nothing should happen

    @Test
    fun `opening, tapping the title and leaving writes nothing`() {
        val open = open("<h1>End</h1>", "A <b>title</b> &amp; more")
        assertEquals("A <b>title</b> &amp; more", open.title.title)
        Keyboard(open.title).run { adopt(3, 5); connection.setComposingText(word(open, 3, 5), 1); pause(); finish() }
        open.title.onTextContextMenuItem(android.R.id.selectAll)
        open.editor.requestFocus()
        pause()
        assertTrue(open.saver.close())
        assertEquals(emptyList(), saved)
        assertNull(open.failure())
    }

    private val checklist = tl(task("a"), done("b")) + "<h2>c</h2>"

    /** Saving this note as it is would add a paragraph to it. */
    @Test
    fun `opening a checklist note, tapping its words and leaving writes nothing`() {
        val open = open(checklist)
        pause()
        val (x, y) = open.editor.box(2)
        open.editor.tap(x + 40, y)
        Keyboard(open.editor).run { adopt(2, 3); finish() }
        // A finger that comes down on a box and scrolls.
        open.editor.tap(x, y, x to y + 40, last = MotionEvent.ACTION_CANCEL)
        pause()
        assertTrue(open.saver.close())
        assertEquals(emptyList(), saved)
    }

    @Test
    fun `a tick is an edit, saved once, and one taken back before the save is none`() {
        val open = open("${tl(task("a"), done("b"))}<p>c</p>")
        pause()
        open.editor.tapBox(0)
        open.editor.tapBox(0)
        pause()
        assertEquals(emptyList(), saved)
        // The keyboard holds a word. The tick does not wait for it.
        open.editor.requestFocus()
        Keyboard(open.editor).adopt(2, 3)
        open.editor.tapBox(0)
        pause()
        assertEquals("Title" to "${tl(done("a"), done("b"))}<p>c</p>", saved.single())
        assertTrue(open.saver.close())
        assertEquals(1, saved.size)
    }

    private fun word(open: OpenNote, from: Int, to: Int) = open.title.title.substring(from, to)

    @Test
    fun `the title does not go into Android's saved state`() {
        val open = open(title = "secret").apply { title.id = 1 }
        val state = SparseArray<Parcelable>()
        open.title.saveHierarchyState(state)
        assertFalse(Bundle().apply { putSparseParcelableArray("views", state) }.toString().contains("secret"))
        assertEquals(0, state.size())
    }

    @Test
    fun `sharing takes the words on screen, a word being typed too, and is not a save`() {
        val open = open("<h2>a</h2>", "Title")
        open.editor.requestFocus()
        open.editor.setSelection(1)
        Keyboard(open.editor).compose("bc")
        Keyboard(open.title).run { open.title.setSelection(5); compose("s") }
        val words = open.words()
        assertEquals("Titles", words.title)
        assertEquals(NoteHtmlParser.parse("<h2>abc</h2><p></p>"), words.document)
        assertEquals(emptyList(), saved)
        assertTrue(open.saver.hasUnsavedWords())
        assertTrue(open.saver.flush())
        assertEquals("Titles" to "<h2>abc</h2><p></p>", saved.single())
    }

    // The title

    @Test
    fun `return goes to the start of the body and types nothing, whichever way it comes`() {
        val ways = listOf<(Keyboard) -> Unit>(
            { it.connection.performEditorAction(EditorInfo.IME_ACTION_NEXT) },
            { it.connection.commitText("\n", 1) },
            { it.key(KeyEvent.KEYCODE_ENTER) },
        )
        for (way in ways) {
            val open = open()
            open.editor.setSelection(3)
            val keyboard = Keyboard(open.title)
            keyboard.compose("s")
            way(keyboard)
            settleLooper()
            assertEquals("Titles", open.title.title)
            assertTrue(open.editor.isFocused)
            assertEquals(0, open.editor.selectionStart)
            pause()
            assertEquals("Titles" to "<p>body</p>", saved.last())
        }
    }

    @Test
    fun `a composing word of the title waits, and leaving saves it once`() {
        val open = open()
        Keyboard(open.title).compose("two")
        pause()
        assertEquals(emptyList(), saved)
        assertTrue(open.saver.hasUnsavedWords())
        assertTrue(open.saver.close())
        assertEquals(listOf("Titletwo" to "<p>body</p>"), saved)
    }

    @Test
    fun `a save that waited for the title's word runs when the word ends`() {
        val open = open()
        val keyboard = Keyboard(open.title)
        keyboard.compose("s")
        pause()
        keyboard.connection.commitText("s", 1)
        assertEquals(listOf("Titles" to "<p>body</p>"), saved)
        // And when the reader taps the body instead.
        Keyboard(open.title).compose("x")
        pause()
        open.editor.requestFocus()
        assertEquals("Titlesx", saved.last().first)
    }

    @Test
    fun `a pasted title is plain text and keeps its lines, and a long one is not cut`() {
        val open = open(title = "")
        assertEquals("Untitled", open.title.hint.toString())
        Keyboard(open.title).paste("one\r\ntwo", "<b>one</b><br>two")
        assertEquals("one\ntwo", open.title.title)
        Keyboard(open.title).paste("x".repeat(6000))
        assertEquals(6007, open.title.title.length)
        pause()
        assertEquals(SaveFailure.TITLE_TOO_LONG, open.failure())
        assertEquals(6007, open.title.title.length)
        open.title.setText("short")
        pause()
        assertNull(open.failure())
        assertEquals("short", saved.last().first)
    }

    // A failed save

    @Test
    fun `a failed save keeps the words on screen, and retry stores the newest`() {
        val open = open()
        keys = null
        open.editor.setSelection(4)
        Keyboard(open.editor).run { compose("one"); finish() }
        pause()
        assertEquals(SaveFailure.LOCKED, open.failure())
        assertFalse(open.retry())
        assertEquals(SaveFailure.LOCKED, open.failure())
        assertEquals("bodyone", open.editor.text.toString())
        Keyboard(open.editor).compose("two")
        keys = HeldKeys(fakeKey(), ownUser)
        assertTrue(open.retry())
        assertNull(open.failure())
        assertEquals(listOf("Title" to "<p>bodyonetwo</p>"), saved)
        assertEquals(AutosaveState.SavedOnDevice, open.saver.state.value)
    }

    @Test
    fun `copy takes the words, a composing one too, hides the banner, and the next edit brings it back`() {
        val open = open("<ul><li><p>a</p></li></ul><p>b</p>")
        store.failure = IllegalStateException("disk full")
        Keyboard(open.title).run { compose("s"); finish() }
        pause()
        assertEquals(SaveFailure.WRITE_FAILED, open.failure())
        open.editor.setSelection(3)
        Keyboard(open.editor).compose("c")
        assertTrue(open.copy())
        assertEquals("Titles\n\n• a\nbc", clipboard(open).primaryClip!!.getItemAt(0).text.toString())
        assertTrue(clipboard(open).primaryClip!!.description.extras.getBoolean("android.content.extra.IS_SENSITIVE"))
        assertNull(open.failure())
        // Copied is not saved.
        assertIsFailed(open)
        assertTrue(open.saver.hasUnsavedWords())
        Keyboard(open.editor).run { compose("d"); finish() }
        assertEquals(SaveFailure.WRITE_FAILED, open.failure())
        store.failure = null
        assertTrue(open.retry())
        assertEquals("<ul><li><p>a</p></li></ul><p>bcd</p>", saved.single().second)
    }

    private fun assertIsFailed(open: OpenNote) = assertTrue(open.saver.state.value is AutosaveState.Failed)
}
