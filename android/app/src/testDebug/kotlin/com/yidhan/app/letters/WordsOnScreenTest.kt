package com.yidhan.app.letters

import android.widget.LinearLayout
import com.yidhan.app.editor.EditorSelfCheck
import com.yidhan.app.editor.OpenNote
import com.yidhan.app.editor.activity
import com.yidhan.app.library.EditingApp
import com.yidhan.app.library.NoteView
import com.yidhan.core.crypto.NoteValidation
import com.yidhan.core.letters.LetterRefusal
import com.yidhan.core.letters.LetterSheet
import com.yidhan.core.library.noteId
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.cancel
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** A letter carries what the reader sees. Here the screen and the store differ for a moment, which the note's own screen soon ends. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class WordsOnScreenTest {
    private val app = EditingApp()

    @AfterTest
    fun stop() = app.scope.cancel()

    /** The note in an editor that is never read again, as its screen would. */
    private fun edit(): OpenNote {
        app.server.put(app.rows.note(1, "One", "<p>a</p>"))
        app.unlock()
        val view = assertIs<NoteView.Editor>(app.wait { app.notes.read(noteId(1)) })
        val activity = activity()
        val open = OpenNote(activity, view.note, EditorSelfCheck.COLORS, view.file, app.notes::held, app.scope)
        activity.setContentView(LinearLayout(activity).apply { addView(open.title); addView(open.editor) })
        app.notes.showing(open, view)
        return open
    }

    private fun share(): LetterSheet {
        app.notes.shareAsLetter()
        return assertNotNull(app.notes.letter).also { sheet -> app.until { sheet.state.value.phase == LetterSheet.Phase.READY } }
    }

    private fun refused(sheet: LetterSheet, refusal: LetterRefusal) {
        assertNull(sheet.create())
        assertEquals(refusal, sheet.state.value.refusal)
        assertEquals(emptyList(), app.letters.writes)
    }

    @Test
    fun `another device's version that the editor did not take is not shared`() {
        edit()
        val sheet = share()
        assertNull(sheet.state.value.refusal)
        // The editor cannot keep a link, so the words on screen stay the old ones.
        app.server.put(app.rows.note(1, "One", "<p>see <a href=\"https://example.test\">this</a></p>"))
        app.wait { app.library.load().join() }
        refused(sheet, LetterRefusal.NOT_ON_SCREEN)
    }

    @Test
    fun `words that came after the sheet and are not saved hold the letter back`() {
        val open = edit()
        val sheet = share()
        open.title.setText("x".repeat(NoteValidation.MAX_TITLE_LENGTH + 1))
        refused(sheet, LetterRefusal.UNSAVED_WORDS)
        open.title.setText("One")
        assertTrue(open.saver.flush())
        app.wait { assertNotNull(sheet.create()).join() }
        assertNotNull(sheet.state.value.link)
    }

    @Test
    fun `a note in the trash elsewhere, with words being written here, offers no letter`() {
        val open = edit()
        assertTrue(app.notes.offersLetter)
        open.title.setText("Two")
        app.server.put(app.rows.note(1, "One", "<p>a</p>", deletedAt = "2026-12-20T00:00:00+00:00"))
        app.wait { app.library.load().join() }
        assertTrue(open.isInTrash)
        assertFalse(app.notes.offersLetter)
        app.notes.shareAsLetter()
        assertNull(app.notes.letter)
    }
}
