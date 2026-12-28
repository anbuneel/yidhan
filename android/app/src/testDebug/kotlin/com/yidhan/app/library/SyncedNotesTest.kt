package com.yidhan.app.library

import android.widget.LinearLayout
import com.yidhan.app.editor.EditorSelfCheck
import com.yidhan.app.editor.Keyboard
import com.yidhan.app.editor.OpenNote
import com.yidhan.app.editor.activity
import com.yidhan.core.conflict.ConflictChoice
import com.yidhan.core.crypto.NoteCipher
import com.yidhan.core.crypto.NoteValidation
import com.yidhan.core.crypto.ReadNote
import com.yidhan.core.editor.NoteSaveCopy
import com.yidhan.core.library.LibraryFailure
import com.yidhan.core.library.LibraryState
import com.yidhan.core.library.ServerNoteRow
import com.yidhan.core.library.noteId
import com.yidhan.core.notehtml.ReadOnlyReason
import com.yidhan.core.store.AutosaveState
import com.yidhan.core.store.SaveFailure
import com.yidhan.core.sync.SchemaGuard
import com.yidhan.core.sync.SchemaVersionRead
import com.yidhan.store.SyncStatus
import java.io.File
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.cancel
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** The open note over the real session, store and sync, with a server in memory. Where nothing may be edited comes first. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35])
@OptIn(ExperimentalCoroutinesApi::class)
class SyncedNotesTest {
    private var app = EditingApp()
    private val server get() = app.server
    private val notes get() = app.notes

    @AfterTest
    fun stop() = app.scope.cancel()

    private fun unlockWith(vararg rows: ServerNoteRow) {
        rows.forEach(server::put)
        app.unlock()
    }

    private fun read(number: Int = 1) = app.wait { notes.read(noteId(number)) }

    /** Opens the note as its screen does. */
    private fun edit(number: Int = 1): OpenNote = show(assertIs<NoteView.Editor>(read(number)))

    private fun show(view: NoteView.Editor): OpenNote {
        val activity = activity()
        val open = OpenNote(activity, view.note, EditorSelfCheck.COLORS, view.file, notes::held, app.scope)
        activity.setContentView(LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL; addView(open.title); addView(open.editor) })
        open.editor.requestFocus()
        notes.showing(open, view)
        return open
    }

    private fun OpenNote.type(words: String) {
        editor.setSelection(editor.length())
        Keyboard(editor).commit(words)
    }

    /** What is stored on this device. */
    private fun here(number: Int = 1) = app.stored { it.note(noteId(number)) }

    private fun text(row: ServerNoteRow?) =
        row?.let { NoteCipher.read(it.fields, it.id, app.account.userId, app.account.master()) }.let { (it as? ReadNote.Opened)?.text }

    private val OpenNote.words get() = title.title to editor.html()

    // Where nothing may be edited

    @Test
    fun `a real account reads the server, and no file, check or sync is made for it`() {
        app = EditingApp(mayEdit = false)
        app.unlock()
        app.library.open(noteId(1))
        app.library.close()
        app.wait { app.library.load().join() }
        assertEquals(2, app.serverReads)
        assertEquals(listOf<String?>("First fake note", "Second fake note"), app.titles)
        assertFalse(notes.holds(app.account.userId))
        assertFalse(app.database.exists())
        assertEquals(0, app.schemaReads)
        assertEquals(emptyList(), server.writes)
    }

    @Test
    fun `a refused, locked, trashed or missing note, and one in conflict, give no editor`() {
        unlockWith(
            app.rows.note(1, "Linked", "<p><a href=\"https://example.test\">x</a></p>"),
            app.rows.corrupted(2),
            app.rows.note(3, "Faded", deletedAt = "2026-12-20T00:00:00+00:00"),
            app.rows.note(5, "Both", "<p>a</p>"),
        )
        assertEquals(NoteView.ReadOnly(ReadOnlyReason.LINK), read(1))
        app.library.open(noteId(2))
        assertNull(app.shown.open)
        assertEquals(NoteView.Gone, read(2))
        assertEquals(NoteView.Gone, read(3))
        assertEquals(NoteView.Gone, read(4))

        val open = edit(5)
        open.type("b")
        server.put(app.rows.note(5, "Both", "<p>theirs</p>"))
        assertTrue(open.saver.flush())
        app.until { app.stored { it.note(noteId(5))!!.syncStatus == SyncStatus.CONFLICT } }
        notes.left(open)
        assertIs<NoteView.InConflict>(read(5))
        assertEquals(emptyList(), server.writes)
    }

    @Test
    fun `opening a note, tapping about and leaving writes nothing`() {
        unlockWith(app.rows.note(1, "One", "<h1>End</h1>"))
        val before = here()
        val open = edit()
        open.title.requestFocus()
        open.editor.requestFocus()
        notes.flush()
        notes.left(open)
        app.library.open(noteId(1))
        app.library.close()
        assertEquals(before, here())
        assertEquals(emptyList(), server.writes)
        assertFalse(app.keptWords.exists())
    }

    @Test
    fun `a database that is behind opens notes to read only, and only a definite yes ends that`() {
        app.schema = SchemaVersionRead.Version(0)
        unlockWith(app.rows.note(1, "One"))
        assertEquals(LibraryState.Failed(LibraryFailure.DATABASE_BEHIND), app.library.state.value)
        app.schema = SchemaVersionRead.Nothing
        app.wait { app.library.load().join() }
        assertEquals(LibraryState.Failed(LibraryFailure.DATABASE_BEHIND), app.library.state.value)
        app.schema = SchemaVersionRead.Version(SchemaGuard.REQUIRED_VERSION)
        app.wait { app.library.load().join() }
        assertIs<NoteView.Editor>(read())

        val reads = app.schemaReads
        app.wait { app.library.load().join() }
        assertEquals(reads, app.schemaReads)
    }

    // Saving and sending

    @Test
    fun `synced is said only once the server has answered for the words on screen`() {
        unlockWith(app.rows.note(1, "One", "<p>a</p>"))
        val open = edit()
        assertTrue(notes.isSynced(open))
        val answer = CompletableDeferred<Unit>()
        server.holding = answer
        open.type("b")
        assertTrue(open.saver.flush())
        assertFalse(notes.isSynced(open))
        assertEquals(AutosaveState.SavedOnDevice, open.saver.state.value)
        // A second save while the first is on its way goes too.
        open.type("c")
        assertTrue(open.saver.flush())
        answer.complete(Unit)
        app.until { notes.isSynced(open) }
        assertEquals("<p>abc</p>", text(server.notes[noteId(1)])?.content)
    }

    @Test
    fun `offline, words are saved here, show in the library and go with the next sync`() {
        unlockWith(app.rows.note(1, "One", "<p>a</p>"), app.rows.note(2, "Two"))
        app.library.open(noteId(1))
        val open = edit()
        server.isDown = true
        open.title.setText("Renamed here")
        assertTrue(open.saver.flush())
        notes.left(open)
        app.library.close()
        assertEquals("Renamed here", app.titles.first())
        app.wait { app.library.load().join() }
        assertEquals(LibraryFailure.OFFLINE, app.shown.refreshFailure)
        assertFalse(notes.isSynced(open))
        assertEquals("One", text(server.notes[noteId(1)])?.title)

        server.isDown = false
        app.stored { store -> store.queueEntries() }.let { assertEquals(1, it.size) }
        app.until {
            app.wait { app.library.load().join() }
            text(server.notes[noteId(1)])?.title == "Renamed here"
        }
        assertNull(app.shown.refreshFailure)
    }

    @Test
    fun `a new note is stored with its first words, and not before`() {
        unlockWith(app.rows.note(1, "One"))
        val id = assertNotNull(notes.newNote())
        app.library.openNew(id)
        val open = show(assertIs<NoteView.Editor>(app.wait { notes.read(id) }))
        assertTrue(open.saver.flush())
        assertNull(app.stored { it.note(id) })
        open.type("Hello")
        assertTrue(open.saver.flush())
        app.until { notes.isSynced(open) }
        notes.left(open)
        app.library.close()
        assertEquals(2, app.shown.notes.size)
        assertEquals(listOf("insert $id"), server.writes)
        // Left empty, it was never there.
        val other = assertNotNull(notes.newNote())
        notes.left(show(assertIs<NoteView.Editor>(app.wait { notes.read(other) })))
        assertEquals(NoteView.Gone, app.wait { notes.read(other) })
    }

    // The line over the note, where no word changes

    @Test
    fun `a synced note opened offline says so, whatever a keyboard, a tag or a pin does there`() {
        unlockWith(app.rows.note(1, "One", "<p>one two</p>"))
        app.goOnline(false)
        val open = edit()
        assertEquals(NoteSaveCopy.SYNCED, notes.status(open))
        Keyboard(open.editor).run { adopt(0, 3); connection.setComposingText("one", 1) }
        assertEquals(NoteSaveCopy.SYNCED, notes.status(open))
        app.pass(2.seconds)
        Keyboard(open.editor).finish()
        app.pass(2.seconds)
        assertEquals(NoteSaveCopy.SYNCED, notes.status(open))
        assertNull(notes.actions.createTag("tag", noteId(1)))
        assertEquals(NoteSaveCopy.SYNCED, notes.status(open))
        // Something of the note itself waits now.
        notes.actions.setPinned(noteId(1), true)
        assertEquals(NoteSaveCopy.SAVED_HERE, notes.status(open))
        app.goOnline(true)
        app.wait { app.library.load().join() }
        app.until { notes.isSynced(open) }
        assertEquals(listOf("update ${noteId(1)}"), server.writes)
    }

    @Test
    fun `words typed offline are saved here until they have arrived, also when they are the old ones again`() {
        unlockWith(app.rows.note(1, "One", "<p>a</p>"))
        val open = edit()
        val answer = CompletableDeferred<Unit>()
        server.writing = answer
        open.type("b")
        assertNull(notes.status(open))
        assertTrue(open.saver.flush())
        assertEquals(NoteSaveCopy.SAVED_HERE, notes.status(open))
        // The server can have "ab" by now, and nobody here knows.
        Keyboard(open.editor).backspace()
        assertTrue(open.saver.flush())
        assertEquals("<p>a</p>", open.editor.html())
        assertEquals(NoteSaveCopy.SAVED_HERE, notes.status(open))
        answer.complete(Unit)
        app.until { notes.isSynced(open) }
        assertEquals("<p>a</p>", text(server.notes[noteId(1)])?.content)
    }

    @Test
    fun `an empty new note, a failed save and a note in the trash never say synced`() {
        unlockWith(app.rows.note(1, "One", "<p>a</p>"), app.rows.note(2, "Two"))
        val new = assertNotNull(notes.newNote())
        val empty = show(assertIs<NoteView.Editor>(app.wait { notes.read(new) }))
        assertNull(notes.status(empty))
        assertTrue(empty.saver.flush())
        assertNull(notes.status(empty))
        notes.left(empty)
        assertNull(notes.status(empty))

        val open = edit()
        open.makeTooLong()
        // The banner says it, until Copy takes it away.
        assertNull(notes.status(open))
        assertTrue(open.copy())
        assertEquals(NoteSaveCopy.NOT_SAVED, notes.status(open))
        open.title.setText("One")
        assertTrue(open.saver.flush())
        assertEquals(NoteSaveCopy.SYNCED, notes.status(open))

        open.type("b")
        server.put(app.rows.note(1, "One", "<p>a</p>", deletedAt = "2026-12-20T00:00:00+00:00"))
        app.wait { app.library.load().join() }
        assertTrue(open.isInTrash)
        assertTrue(open.saver.flush())
        app.until { app.waiting == 0L }
        app.pass()
        assertEquals(NoteSaveCopy.SAVED_HERE, notes.status(open))
    }

    @Test
    fun `a word that an update ends is saved all the same`() {
        unlockWith(app.rows.note(1, "One", "<p>a</p>"))
        val open = edit()
        open.editor.setSelection(1)
        Keyboard(open.editor).compose("bc")
        // Its save is due, and waits for the word.
        app.pass(2.seconds)
        assertEquals("<p>a</p>", text(server.notes[noteId(1)])?.content)
        server.put(app.rows.note(1, "One", "<p>theirs</p>"))
        val readings = notes.readings
        app.wait { app.library.load().join() }
        app.until { notes.readings > readings }
        assertIs<NoteView.InConflict>(read())
        app.library.open(noteId(1))
        app.library.close()
        assertEquals("<p>abc</p>", app.shown.notes.single().opened?.text?.content)
    }

    // Another device

    @Test
    fun `another device's version comes on screen, title and body, and is not saved back`() {
        unlockWith(app.rows.note(1, "One", "<p>a</p>"))
        val open = edit()
        // Android holds the word at the caret as composing, though nobody typed it.
        Keyboard(open.editor).connection.setComposingRegion(0, 1)
        server.put(app.rows.note(1, "Theirs", "<h2>New</h2><p>words</p>"))
        app.wait { app.library.load().join() }
        assertEquals("Theirs" to "<h2>New</h2><p>words</p>", open.words)
        assertTrue(notes.isSynced(open))
        assertTrue(open.saver.isSaved)
        open.title.onTextContextMenuItem(android.R.id.undo)
        open.editor.undo()
        assertTrue(open.saver.flush())
        assertEquals("Theirs" to "<h2>New</h2><p>words</p>", open.words)
        assertEquals(emptyList(), server.writes)
        // Typing goes on from there.
        open.type("!")
        assertTrue(open.saver.flush())
        app.until { notes.isSynced(open) }
        assertEquals("<h2>New</h2><p>words!</p>", text(server.notes[noteId(1)])?.content)
    }

    @Test
    fun `another device's version under unsaved words stays off the screen, and the save keeps both`() {
        unlockWith(app.rows.note(1, "One", "<p>a</p>"))
        val open = edit()
        open.type("b")
        server.put(app.rows.note(1, "One", "<p>theirs</p>"))
        val readings = notes.readings
        app.wait { app.library.load().join() }
        assertEquals("<p>ab</p>", open.editor.html())
        assertEquals(readings, notes.readings)
        assertTrue(open.saver.flush())
        app.until { notes.readings > readings }
        assertIs<NoteView.InConflict>(read())
        assertEquals("<p>theirs</p>", text(server.notes[noteId(1)])?.content)
        assertNotNull(app.stored { it.conflict(noteId(1)) })
        app.library.open(noteId(1))
        app.library.close()
        assertEquals("<p>ab</p>", app.shown.notes.single().opened?.text?.content)
    }

    @Test
    fun `a note deleted or trashed elsewhere closes, unless words are being written`() {
        for (isTrashed in listOf(true, false)) for (isWriting in listOf(false, true)) {
            app = EditingApp()
            app.database.delete()
            unlockWith(app.rows.note(1, "One", "<p>a</p>"), app.rows.note(2, "Two"))
            val case = "trashed $isTrashed, writing $isWriting"
            val open = edit()
            if (isWriting) open.type("b")
            val before = notes.readings
            if (isTrashed) server.put(app.rows.note(1, "One", "<p>a</p>", deletedAt = "2026-12-20T00:00:00+00:00")) else server.notes.remove(noteId(1))
            app.wait { app.library.load().join() }
            assertEquals(isWriting, notes.readings == before, case)
            assertEquals(isWriting && isTrashed, open.isInTrash, case)
            if (!isWriting) {
                assertEquals(NoteView.Gone, read(), case)
            } else {
                assertTrue(open.saver.flush(), case)
                assertEquals(isTrashed, here()!!.syncStatus != SyncStatus.CONFLICT, case)
                // The rest of the visit goes on, in the trash too.
                if (isTrashed) {
                    app.until { app.stored { it.queueEntries() }.isEmpty() }
                    assertTrue(open.isInTrash, case)
                    assertEquals("<p>ab</p>", text(server.notes[noteId(1)])?.content)
                }
            }
            app.scope.cancel()
        }
    }

    @Test
    fun `a version this editor cannot keep goes to the reader`() {
        unlockWith(app.rows.note(1, "One", "<p>a</p>"))
        edit()
        val before = notes.readings
        server.put(app.rows.note(1, "One", "<p><a href=\"file:///a\">a</a></p>"))
        app.wait { app.library.load().join() }
        assertTrue(notes.readings > before)
        assertEquals(NoteView.ReadOnly(ReadOnlyReason.LINK), read())
    }

    // Leaving with words that are not saved

    private fun OpenNote.makeTooLong() {
        title.setText("x".repeat(NoteValidation.MAX_TITLE_LENGTH + 1))
        assertFalse(saver.flush())
        assertEquals(AutosaveState.Failed(SaveFailure.TITLE_TOO_LONG), saver.state.value)
    }

    @Test
    fun `a lock saves the last word, takes every word off the screen and stops the note`() {
        unlockWith(app.rows.note(1, "One", "<p>a</p>"))
        app.library.open(noteId(1))
        val open = edit()
        Keyboard(open.editor).run { open.editor.setSelection(1); compose("bc") }
        app.session.lock()
        assertEquals("" to "", open.title.title to open.editor.text.toString())
        open.editor.undo()
        assertEquals("", open.editor.text.toString())
        assertFalse(app.keptWords.exists())
        assertNull(app.wait { notes.read(noteId(1)) })
        // Its screen goes only after the next frame.
        notes.removed(open)
        app.unlockAgain()
        assertNull(app.wait { notes.noteToOpen() })
        assertEquals("<p>abc</p>", edit().editor.html())
    }

    @Test
    fun `a lock saves and empties every screen of a note, not only the last one that opened`() {
        unlockWith(app.rows.note(1, "One", "<p>a</p>"))
        val screens = listOf(edit(), edit())
        screens.first().type("b")
        assertNull(notes.status(screens.first()))
        app.session.lock()
        assertEquals(listOf("", ""), screens.map { it.editor.text.toString() })
        app.unlockAgain()
        assertEquals("<p>ab</p>", edit().editor.html())
    }

    @Test
    fun `words a lock could not save are kept encrypted and come back after the unlock, once`() {
        unlockWith(app.rows.note(1, "One", "<p>a</p>"))
        val open = edit()
        open.type("b")
        open.makeTooLong()
        app.session.lock()
        assertEquals("", open.title.title)
        assertTrue(app.keptWords.exists())
        assertFalse("xxxx" in app.keptWords.readText(Charsets.ISO_8859_1))

        app.unlockAgain()
        assertEquals(noteId(1), app.wait { notes.noteToOpen() })
        assertNull(app.wait { notes.noteToOpen() })
        val again = edit()
        assertEquals("<p>ab</p>", again.editor.html())
        assertEquals(NoteValidation.MAX_TITLE_LENGTH + 1, again.title.title.length)
        assertFalse(again.saver.flush())
        again.title.setText("Short")
        assertTrue(again.saver.flush())
        assertFalse(app.keptWords.exists())
        app.until { notes.isSynced(again) }
        assertEquals("Short" to "<p>ab</p>", text(server.notes[noteId(1)])?.run { title to content })
        app.session.lock()
        app.unlockAgain()
        assertNull(app.wait { notes.noteToOpen() })
    }

    @Test
    fun `words that a full disk loses at a lock are said to be lost, to their reader only, until read`() {
        unlockWith(app.rows.note(1, "One", "<p>a</p>"))
        assertFalse(notes.hasLostWords)
        // Nothing can be written where either way of writing the file wants to.
        val blocked = listOf("", ".new", ".bak").map { File("${app.keptWords.path}$it/x").apply { mkdirs() } }
        val open = edit()
        open.type("b")
        open.makeTooLong()
        app.session.lock()
        assertFalse(notes.hasLostWords)
        app.unlockAgain()
        assertTrue(notes.hasLostWords)
        assertNull(app.wait { notes.noteToOpen() })
        notes.dismissLostWords()
        assertFalse(notes.hasLostWords)
        blocked.forEach { it.parentFile!!.deleteRecursively() }
    }

    @Test
    fun `kept words whose note changed or went meanwhile are never written over the other version`() {
        for (change in listOf<() -> Unit>(
            { server.put(app.rows.note(1, "One", "<p>theirs</p>")) },
            // Not one the editor can open.
            { server.put(app.rows.note(1, "One", "<p><a href=\"file:///a\">theirs</a></p>")) },
            { server.notes.remove(noteId(1)) },
        )) {
            app = EditingApp()
            app.database.delete()
            unlockWith(app.rows.note(1, "One", "<p>a</p>"), app.rows.note(2, "Two"))
            val open = edit()
            open.type("b")
            open.makeTooLong()
            app.session.lock()
            change()
            app.unlockAgain()
            assertEquals(noteId(1), app.wait { notes.noteToOpen() })
            val again = edit()
            assertEquals("<p>ab</p>", again.editor.html())
            again.title.setText("Mine")
            assertTrue(again.saver.flush())
            assertEquals(SyncStatus.CONFLICT, here()!!.syncStatus)
            app.until { notes.readings > 0 && app.stored { it.conflict(noteId(1)) } != null }
            assertFalse(server.writes.any { "${noteId(1)}" in it })
            app.scope.cancel()
        }
    }

    @Test
    fun `a new screen for the same note has the words the last one could not save, and leaving gives them up`() {
        unlockWith(app.rows.note(1, "One", "<p>a</p>"))
        val open = edit()
        open.type("b")
        open.makeTooLong()
        notes.removed(open)
        val again = edit()
        assertEquals("<p>ab</p>", again.editor.html())
        assertFalse(again.saver.flush())
        notes.flush()
        assertTrue(app.keptWords.exists())
        notes.left(again)
        assertFalse(app.keptWords.exists())
        assertEquals("One" to "<p>a</p>", edit().words)
    }

    @Test
    fun `the writer's place is for the next screen of the same version only, and once`() {
        unlockWith(app.rows.note(1, "One", "<p>a</p>"), app.rows.note(2, "Two"))
        /** The next screen of note 1 or [number], after Android has taken this one away and [meanwhile]. */
        fun next(number: Int = 1, meanwhile: () -> Unit = {}): OpenNote {
            val open = edit()
            open.editor.setSelection(1)
            notes.screenStopped(open, isRemade = true)
            notes.removed(open, isRemade = true)
            meanwhile()
            return edit(number)
        }
        next().let {
            it.editor.setSelection(0)
            assertTrue(notes.returnTo(it))
            assertEquals(1, it.editor.selectionStart)
            assertFalse(notes.returnTo(it))
            notes.left(it)
        }
        for (another in listOf<() -> OpenNote>(
            { next(number = 2) },
            { next { notes.forgetPlace() } },
            { next { app.session.lock(); app.unlockAgain() } },
            { next { server.put(app.rows.note(1, "One", "<p>theirs</p>")); app.wait { app.library.load().join() } } },
        )) {
            val open = another()
            assertFalse(notes.returnTo(open))
            notes.left(open)
        }
    }

    @Test
    fun `there is no place to go back to after the choice between two versions`() {
        unlockWith(app.rows.note(1, "One", "<p>a</p>"))
        val open = edit()
        open.type("b")
        server.put(app.rows.note(1, "One", "<p>theirs</p>"))
        notes.screenStopped(open, isRemade = true)
        notes.removed(open, isRemade = true)
        app.until { here()!!.syncStatus == SyncStatus.CONFLICT }
        val conflicts = assertIs<NoteView.InConflict>(read()).conflicts
        // For the words from here, so it is the same version as before.
        val preview = app.wait { conflicts.preview(noteId(1)) }!!
        app.wait { conflicts.resolve(preview, ConflictChoice.LOCAL) }
        val next = edit()
        assertEquals("ab", next.editor.text.toString())
        assertFalse(notes.returnTo(next))
    }

    @Test
    fun `a lock during a sync stores nothing more`() {
        unlockWith(app.rows.note(1, "One", "<p>a</p>"))
        val answer = CompletableDeferred<Unit>()
        server.holding = answer
        server.put(app.rows.note(1, "One", "<p>theirs</p>"))
        val load = app.library.load()
        app.session.lock()
        answer.complete(Unit)
        app.until { load.isCompleted }
        assertEquals(LibraryState.Idle, app.library.state.value)
        assertEquals(app.rows.note(1, "One", "<p>a</p>").fields.contentHash, here()!!.contentHash)
    }
}
