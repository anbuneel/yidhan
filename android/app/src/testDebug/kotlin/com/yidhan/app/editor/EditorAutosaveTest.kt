package com.yidhan.app.editor

import android.os.Looper
import com.yidhan.core.session.HeldKeys
import com.yidhan.core.store.AutosaveState
import com.yidhan.core.store.NoteAutosaver
import com.yidhan.core.store.RecordingNoteStore
import com.yidhan.core.store.fakeKey
import com.yidhan.core.store.opened
import com.yidhan.core.store.openedNote
import com.yidhan.core.store.ownUser
import java.time.Duration
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.cancel
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** The real editor under the autosaver, which `core`'s tests drive with a fake one. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], qualifiers = "w400dp-h1300dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class EditorAutosaveTest {
    private val scope = MainScope()
    private val store = RecordingNoteStore()
    private val saved get() = store.writes.map { it.opened().content }

    @AfterTest
    fun stop() = scope.cancel()

    private fun open(html: String): Pair<NoteEditText, NoteAutosaver> {
        val note = openedNote(html)
        val view = showEditor { EditorSelfCheck.newEditor(it, note.body) }
        val saver = NoteAutosaver(note, view, store, { HeldKeys(fakeKey(), ownUser) }, scope)
        view.onEdit = saver::edited
        return view to saver
    }

    private fun pause(milliseconds: Long) = shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(milliseconds))

    /** Saving this note as it stands would add a paragraph after the heading. */
    @Test
    fun `opening, tapping and leaving a note writes nothing`() {
        val (view, saver) = open("<p>words</p><h1>End</h1>")
        for (at in 0..view.length()) view.setSelection(at)
        // A tap: the keyboard takes the word over and gives it back.
        Keyboard(view).run { adopt(0, 5); connection.setComposingText("words", 1); pause(30_000); finish() }
        pause(30_000)
        assertFalse(saver.hasUnsavedWords())
        assertTrue(saver.flush())
        assertTrue(saver.close())
        assertEquals(emptyList(), saved)
        assertEquals(AutosaveState.Idle, saver.state.value)
    }

    @Test
    fun `a composing word waits, and closing the note saves it once`() {
        val (view, saver) = open("<p>one</p>")
        view.setSelection(3)
        Keyboard(view).compose("two")
        pause(30_000)
        assertEquals(emptyList(), saved)
        assertTrue(saver.hasUnsavedWords())
        assertTrue(saver.close())
        assertEquals(listOf("<p>onetwo</p>"), saved)
        pause(30_000)
        assertEquals(1, store.writes.size)
    }

    @Test
    fun `a save that came due while composing runs when the word ends`() {
        val (view, saver) = open("<p>one</p>")
        view.setSelection(3)
        val keyboard = Keyboard(view)
        keyboard.compose("two")
        pause(1000)
        assertEquals(emptyList(), saved)
        // The same letters, committed: the text does not change, and no more time passes.
        keyboard.connection.commitText("two", 1)
        assertEquals(listOf("<p>onetwo</p>"), saved)
        pause(30_000)
        assertEquals(1, store.writes.size)
        assertEquals(AutosaveState.SavedOnDevice, saver.state.value)
    }
}
