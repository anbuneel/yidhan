package com.yidhan.app.library

import android.widget.LinearLayout
import com.yidhan.app.editor.EditorSelfCheck
import com.yidhan.app.editor.Keyboard
import com.yidhan.app.editor.OpenNote
import com.yidhan.app.editor.activity
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.NoteCipher
import com.yidhan.core.crypto.NoteValidation
import com.yidhan.core.crypto.ReadNote
import com.yidhan.core.crypto.uuid
import com.yidhan.core.library.LibraryCopy
import com.yidhan.core.library.NoteActionCopy
import com.yidhan.core.library.ServerNoteRow
import com.yidhan.core.library.ServerNoteTagRow
import com.yidhan.core.library.TagCopy
import com.yidhan.core.library.TagNameProblem
import com.yidhan.core.library.noteId
import com.yidhan.core.sync.SchemaVersionRead
import com.yidhan.store.SyncStatus
import com.yidhan.store.sync.openConflicts
import java.time.Instant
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

/** Pin, tags and trash over the real session, library, store and sync. Where nothing may change comes first. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35])
class NoteActionsTest {
    private var app = EditingApp()
    private val server get() = app.server
    private val notes get() = app.notes
    private val actions get() = app.notes.actions
    private val work = uuid("f0000000-0000-4000-8000-000000000001")
    private val home = uuid("f0000000-0000-4000-8000-000000000002")

    @AfterTest
    fun stop() = app.scope.cancel()

    private fun unlockWith(vararg rows: ServerNoteRow) {
        rows.forEach(server::put)
        app.unlock()
    }

    /** Opens the note as the library and its screen do. */
    private fun edit(number: Int = 1): OpenNote {
        app.library.open(noteId(number))
        val view = assertIs<NoteView.Editor>(app.wait { notes.read(noteId(number)) })
        val activity = activity()
        val open = OpenNote(activity, view.note, EditorSelfCheck.COLORS, view.file, notes::held, app.scope)
        activity.setContentView(LinearLayout(activity).apply { addView(open.title); addView(open.editor) })
        open.editor.requestFocus()
        notes.showing(open, view)
        return open
    }

    private fun OpenNote.type(words: String) {
        editor.setSelection(editor.length())
        Keyboard(editor).commit(words)
    }

    private fun here(number: Int = 1) = app.stored { it.note(noteId(number)) }
    private fun queued() = app.stored { store -> store.queueEntries().map { it.operation.stored } }
    private fun text(row: ServerNoteRow) = (NoteCipher.read(row.fields, row.id, app.account.userId, app.account.master()) as ReadNote.Opened).text
    private val notice get() = actions.notice?.text
    private fun tagsOf(number: Int) = app.shown.notes.first { it.id == noteId(number) }.tags.map { it.name }
    private fun link(number: Int, tag: LowercaseUuid) = ServerNoteTagRow(noteId(number).value, tag.value)

    /** Puts note [number] in conflict, with "Not now" chosen. */
    private fun conflict(number: Int = 1) {
        val open = edit(number)
        open.type("mine")
        server.put(app.rows.note(number, "One", "<p>theirs</p>"))
        assertTrue(open.saver.flush())
        app.until { here(number)!!.syncStatus == SyncStatus.CONFLICT }
        notes.left(open)
        // The end of the send opens the conflict by itself.
        app.pass()
        app.wait { assertIs<NoteView.InConflict>(notes.read(noteId(number))).conflicts.dismiss(noteId(number)) }
        app.library.close()
    }

    // Where nothing may change

    @Test
    fun `a real account changes nothing, makes no file and sends nothing, even if a screen asked`() {
        app = EditingApp(mayEdit = false)
        app.unlock()
        val before = app.library.state.value
        actions.setPinned(noteId(1), true)
        actions.moveToTrash(noteId(1))
        actions.restore(noteId(1))
        actions.deletePermanently(noteId(1))
        actions.deletePermanently(listOf(noteId(1)))
        actions.openFaded()
        for (answer in listOf(
            actions.createTag("Work", noteId(1)), actions.renameTag(work, "Home"), actions.deleteTag(work), actions.setTag(work, noteId(1), isOn = true),
        )) assertNotNull(answer)
        app.pass()
        assertEquals(before, app.library.state.value)
        assertEquals(FadedNotes.Failed, actions.faded)
        assertFalse(app.database.exists())
        assertEquals(0, server.requests.get())
    }

    @Test
    fun `behind a lock nothing changes, and the trash and the last line are gone`() {
        server.putTag(work, "Work", noteId(1))
        unlockWith(app.rows.note(1, "One"), app.rows.note(2, "Two", deletedAt = Instant.now().toString()))
        actions.openFaded()
        app.until { actions.faded is FadedNotes.Loaded }
        actions.setPinned(noteId(1), true)
        app.until { app.waiting == 0L }
        actions.moveToTrash(noteId(1))
        assertNotNull(notice)
        app.wait { app.session.lock() }
        assertNull(notice)
        assertEquals(FadedNotes.Loading, actions.faded)
        val before = here()
        actions.restore(noteId(1))
        assertNotNull(actions.deleteTag(work))
        app.pass()
        assertEquals(before, here())
        assertEquals(FadedNotes.Loading, actions.faded)
    }

    @Test
    fun `a note in conflict can be pinned, faded and restored, and stays in conflict with both versions`() {
        unlockWith(app.rows.note(1, "One", "<p>a</p>"))
        conflict()
        val mine = here()!!.contentHash
        val theirs = app.stored { it.conflict(noteId(1))!!.serverContentHash }
        fun check() {
            app.until { app.waiting == 0L }
            assertEquals(SyncStatus.CONFLICT, here()!!.syncStatus)
            assertEquals(mine, here()!!.contentHash)
            assertEquals(theirs, app.stored { it.conflict(noteId(1))!!.serverContentHash })
            assertEquals(emptyList(), app.stored { it.openConflicts() })
            assertNull(app.shown.open)
        }
        actions.setPinned(noteId(1), true)
        assertTrue(app.shown.notes.single().pinned)
        app.until { server.notes.getValue(noteId(1)).pinned }
        check()
        actions.moveToTrash(noteId(1))
        app.until { server.notes.getValue(noteId(1)).deletedAt != null }
        check()
        actions.undoTrash(noteId(1))
        app.until { server.notes.getValue(noteId(1)).deletedAt == null }
        check()
        assertEquals("<p>theirs</p>", text(server.notes.getValue(noteId(1))).content)
    }

    @Test
    fun `a note in conflict is not deleted for good, alone or with the others, and its conflict opens instead`() {
        val at = Instant.now().toString()
        unlockWith(app.rows.note(1, "One", "<p>a</p>"), app.rows.note(2, "Two", deletedAt = at), app.rows.note(3, "Three", deletedAt = at))
        conflict()
        actions.moveToTrash(noteId(1))
        app.until { app.waiting == 0L }
        for ((delete, gone) in listOf<Pair<() -> Unit, Set<Int>>>(
            { actions.deletePermanently(noteId(1)) } to emptySet(),
            { actions.deletePermanently(listOf(noteId(2), noteId(1), noteId(3))) } to setOf(2, 3),
        )) {
            actions.notice?.let(actions::dismiss)
            delete()
            app.until { app.waiting == 0L }
            assertEquals(noteId(1), app.shown.open?.id)
            assertIs<NoteView.InConflict>(app.wait { notes.read(noteId(1)) })
            assertEquals("<p>theirs</p>", text(server.notes.getValue(noteId(1))).content)
            assertEquals(setOf(1, 2, 3) - gone, listOf(1, 2, 3).filter { server.notes.containsKey(noteId(it)) }.toSet())
            // Nothing says that it was deleted.
            assertNull(notice)
            app.library.close()
        }
    }

    @Test
    fun `a note whose words cannot be saved does not go to the trash`() {
        unlockWith(app.rows.note(1, "One", "<p>a</p>"))
        val open = edit()
        open.type("b")
        open.title.setText("x".repeat(NoteValidation.MAX_TITLE_LENGTH + 1))
        actions.moveToTrash(noteId(1))
        assertNull(here()!!.deletedAt)
        assertEquals(emptyList(), queued())
        assertNull(notice)
        assertEquals(noteId(1), app.shown.open?.id)
        // The screen is still alive.
        open.title.setText("Short")
        assertTrue(open.saver.flush())
        assertEquals("Short", app.wait { (notes.read(noteId(1)) as NoteView.Editor).note.title })
    }

    @Test
    fun `a tag that another device deletes while a note is being tagged is not put on it`() {
        server.putTag(work, "Work")
        unlockWith(app.rows.note(1, "One"))
        app.library.toggleFilter(work.value)
        val open = edit()
        server.dropTag(work)
        app.wait { app.library.load().join() }
        val before = here()
        assertEquals(NoteActionCopy.NOT_SAVED, actions.setTag(work, noteId(1), isOn = true))
        assertEquals(TagCopy.SAVE_FAILED, actions.renameTag(work, "Home"))
        // It is gone, which is what was asked for.
        assertNull(actions.deleteTag(work))
        assertEquals(before, here())
        assertEquals(emptyList(), queued())
        assertEquals(emptyList(), app.shown.tags)
        assertEquals(emptyList(), app.shown.filter)
        open.type("still works")
        assertTrue(open.saver.flush())
    }

    @Test
    fun `a tag deleted here right after it was put on a note takes the waiting link with it`() {
        server.putTag(work, "Work")
        unlockWith(app.rows.note(1, "One"))
        server.isDown = true
        assertNull(actions.setTag(work, noteId(1), isOn = true))
        assertEquals(listOf("Work"), tagsOf(1))
        assertNull(actions.deleteTag(work))
        assertEquals(emptyList(), tagsOf(1))
        assertEquals(listOf("delete"), queued())
        server.isDown = false
        app.until { app.wait { app.library.load().join() }; app.waiting == 0L }
        assertTrue(server.tags.isEmpty() && server.links.isEmpty())
    }

    @Test
    fun `a bad name is refused in the web's words, and writes nothing`() {
        server.putTag(work, "Work")
        unlockWith(app.rows.note(1, "One"))
        for ((name, problem) in listOf(
            "  " to TagNameProblem.EMPTY, "x".repeat(21) to TagNameProblem.TOO_LONG, " wORK " to TagNameProblem.TAKEN,
        )) assertEquals(TagCopy.problem(problem), actions.createTag(name, noteId(1)))
        assertEquals(emptyList(), queued())
        assertEquals(1, app.shown.tags.size)
        // Its own name in other letters is no other tag's.
        assertNull(actions.renameTag(work, "WORK"))
        app.until { server.tags.getValue(work).name == "WORK" }
    }

    @Test
    fun `a database that is behind takes no change, and says so`() {
        unlockWith(app.rows.note(1, "One"))
        notes.actions.setPinned(noteId(1), true)
        app.until { app.waiting == 0L }
        app.schema = SchemaVersionRead.Version(0)
        app = EditingApp(server = server).also { it.schema = SchemaVersionRead.Version(0) }
        app.unlock()
        actions.setPinned(noteId(1), false)
        assertEquals(LibraryCopy.EDITING_OFF, notice)
        assertTrue(here()!!.pinned)
    }

    // What they do

    @Test
    fun `fading the open note saves its last words first, closes it, and Undo brings all of it back`() {
        unlockWith(app.rows.note(1, "One", "<p>a</p>"), app.rows.note(2, "Two"))
        server.isDown = true
        val open = edit()
        open.type("b")
        actions.moveToTrash(noteId(1))
        assertEquals(NoteActionCopy.MOVED, notice)
        assertNull(app.shown.open)
        assertEquals(listOf<String?>("Two"), app.titles)
        assertNotNull(here()!!.deletedAt)
        // The screen has nothing left to write.
        open.type("c")
        app.pass()
        actions.undoTrash(checkNotNull(actions.notice?.undo))
        assertEquals(NoteActionCopy.RESTORED, notice)
        assertEquals(listOf<String?>("One", "Two"), app.titles)
        assertEquals("<p>ab</p>", app.shown.notes.first { it.id == noteId(1) }.opened?.text?.content)
        server.isDown = false
        app.until { app.wait { app.library.load().join() }; app.waiting == 0L }
        assertEquals("<p>ab</p>", text(server.notes.getValue(noteId(1))).content)
        assertNull(server.notes.getValue(noteId(1)).deletedAt)
    }

    @Test
    fun `a pin of the open note keeps its unsaved words, and both arrive`() {
        unlockWith(app.rows.note(1, "One", "<p>a</p>"))
        val open = edit()
        open.type("b")
        actions.setPinned(noteId(1), true)
        assertTrue(app.shown.open!!.pinned)
        assertEquals("<p>ab</p>", open.editor.html())
        assertTrue(open.saver.flush())
        app.until { open.isConfirmed }
        assertEquals("<p>ab</p>", text(server.notes.getValue(noteId(1))).content)
        assertTrue(server.notes.getValue(noteId(1)).pinned)
    }

    @Test
    fun `another device's words that a pin's answer brings show in the library`() {
        unlockWith(app.rows.note(1, "One", "<p>a</p>"))
        server.put(app.rows.note(1, "Theirs", "<p>theirs</p>"))
        actions.setPinned(noteId(1), true)
        app.until { app.titles == listOf<String?>("Theirs") }
        assertTrue(app.shown.notes.single().pinned)
        assertEquals(SyncStatus.SYNCED, here()!!.syncStatus)
    }

    @Test
    fun `a new tag goes on the note, and a tag does not move the note's date`() {
        unlockWith(app.rows.note(1, "One"), app.rows.note(2, "Two"))
        val date = here()!!.updatedAt
        assertNull(actions.createTag(" Work ", noteId(1)))
        assertEquals(listOf("Work"), tagsOf(1))
        assertNull(actions.createTag("Unused", null))
        assertEquals(listOf("Unused", "Work"), app.shown.tags.map { it.name })
        assertEquals(date, here()!!.updatedAt)
        app.until { server.links.size == 1 && server.tags.size == 2 }
        val tag = server.tags.keys.first { server.tags.getValue(it).name == "Work" }
        assertEquals(setOf(link(1, tag)), server.links.toSet())
        assertNull(actions.setTag(tag, noteId(1), isOn = false))
        app.until { server.links.isEmpty() }
        assertEquals(emptyList(), tagsOf(1))
    }

    @Test
    fun `the trash has the last 30 days, follows changes, and deletes only what was asked about`() {
        fun ago(days: Long) = Instant.now().minusSeconds(days * 86_400).toString()
        unlockWith(
            app.rows.note(1, "One"), app.rows.note(2, "Two", deletedAt = ago(2)), app.rows.note(3, "Three", deletedAt = ago(3)),
            app.rows.note(4, "Old", deletedAt = ago(31)), app.rows.corrupted(5).copy(deletedAt = ago(5)),
        )
        fun faded() = (actions.faded as? FadedNotes.Loaded)?.notes?.map { it.note.opened?.text?.title }
        actions.openFaded()
        app.until { faded() == listOf("Two", "Three", null) }
        actions.moveToTrash(noteId(1))
        app.until { faded() == listOf("One", "Two", "Three", null) }
        actions.restore(noteId(3))
        assertEquals(NoteActionCopy.RESTORED, notice)
        // The question was asked before note 3 came back and note 1 went.
        actions.deletePermanently(listOf(noteId(2), noteId(3), noteId(5)))
        assertEquals(NoteActionCopy.ALL_DELETED, notice)
        app.until { faded() == listOf("One") && app.waiting == 0L }
        assertEquals(setOf(noteId(1), noteId(3), noteId(4)), server.notes.keys.toSet())
        // One that is in the library again is not deleted by an old question.
        actions.deletePermanently(noteId(3))
        assertEquals(NoteActionCopy.DELETE_FAILED, notice)
        actions.deletePermanently(noteId(1))
        assertEquals(NoteActionCopy.DELETED, notice)
        app.until { server.notes.keys.toSet() == setOf(noteId(3), noteId(4)) }
        actions.closeFaded()
        assertEquals(FadedNotes.Loading, actions.faded)
        actions.setPinned(noteId(3), true)
        app.pass()
        assertEquals(FadedNotes.Loading, actions.faded)
    }

    @Test
    fun `a tag filter follows a tag from another device`() {
        server.putTag(work, "Work", noteId(1))
        server.putTag(home, "Home", noteId(2))
        unlockWith(app.rows.note(1, "One"), app.rows.note(2, "Two"))
        app.library.toggleFilter(work.value)
        assertEquals(listOf(noteId(1)), app.shown.visible.map { it.id })
        assertNull(actions.setTag(work, noteId(2), isOn = true))
        assertEquals(2, app.shown.visible.size)
        app.until { app.waiting == 0L }
        server.dropTag(work)
        app.wait { app.library.load().join() }
        assertEquals(emptyList(), app.shown.filter)
        assertEquals(listOf(listOf("Home"), emptyList()), listOf(tagsOf(2), tagsOf(1)))
    }
}
