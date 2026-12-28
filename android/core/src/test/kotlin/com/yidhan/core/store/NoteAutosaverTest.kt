package com.yidhan.core.store

import com.yidhan.core.crypto.MasterKey
import com.yidhan.core.crypto.NoteText
import com.yidhan.core.crypto.NoteValidation
import com.yidhan.core.session.HeldKeys
import com.yidhan.core.session.VaultKeyHolder
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest

/** Autosave over a recording store and a clock the test moves. Where it must not write comes first. */
@OptIn(ExperimentalCoroutinesApi::class)
class NoteAutosaverTest {
    private val store = RecordingNoteStore()
    private var held: HeldKeys? = HeldKeys(fakeKey(), ownUser)

    private inner class Open(scope: TestScope, note: NoteForEditing, store: NoteWriteStore = this@NoteAutosaverTest.store) {
        val draft = FakeDraft(note)
        val saver = NoteAutosaver(note, draft, store, { held }, scope.backgroundScope, { SAVED_AT })

        init {
            draft.onEdit = saver::edited
        }
    }

    private fun TestScope.open(html: String, title: String = "Fake title", store: NoteWriteStore = this@NoteAutosaverTest.store) =
        Open(this, openedNote(html, title), store)

    private fun TestScope.wait(milliseconds: Long) {
        advanceTimeBy(milliseconds)
        runCurrent()
    }

    private val saved get() = store.writes.map { it.opened() }
    private fun failedWith(failure: SaveFailure) = AutosaveState.Failed(failure)

    // Where it must not write

    @Test
    fun `a note nobody edited is never written`() = runTest {
        val note = open("<h1>Plan</h1>")
        note.saver.edited()
        wait(30_000)
        assertTrue(note.saver.flush())
        assertTrue(note.saver.retry())
        assertTrue(note.saver.close())
        assertTrue(store.writes.isEmpty())
        assertEquals(AutosaveState.Idle, note.saver.state.value)
        assertFalse(note.saver.hasUnsavedWords())
    }

    @Test
    fun `an edit taken back before the save writes nothing`() = runTest {
        val note = open("<p>a</p>")
        note.draft.type("<p>ab</p>")
        note.draft.type("<p>a</p>")
        note.saver.title = "x"
        note.saver.title = "Fake title"
        wait(30_000)
        assertTrue(note.saver.close())
        assertTrue(store.writes.isEmpty())
    }

    @Test
    fun `a composing word is never stored, however long it waits`() = runTest {
        val note = open("<p>a</p>")
        note.draft.compose("<p>a hal</p>")
        wait(30_000)
        note.draft.compose("<p>a half</p>")
        wait(30_000)
        assertTrue(store.writes.isEmpty())
        assertTrue(note.saver.hasUnsavedWords())

        // The save was due, so it does not wait another 800 ms.
        note.draft.endWord()
        assertEquals(listOf(NoteText("Fake title", "<p>a half</p>")), saved)
        wait(30_000)
        assertEquals(1, store.writes.size)
    }

    @Test
    fun `an empty draft never replaces words on the way out`() = runTest {
        for (leave in listOf(NoteAutosaver::flush, NoteAutosaver::close)) {
            val note = open("<p>words</p>", title = "")
            note.draft.type("<p></p>")
            assertTrue(leave(note.saver))
            assertTrue(store.writes.isEmpty())
        }
    }

    @Test
    fun `a new note nobody typed in is not written`() = runTest {
        val note = Open(this, NoteForEditing.new(ownUser))
        note.draft.type("<p>x</p>")
        note.draft.type("")
        wait(30_000)
        assertTrue(note.saver.close())
        assertTrue(store.writes.isEmpty())
    }

    @Test
    fun `words go to the note they were typed in after a switch`() = runTest {
        val first = open("<p>first</p>")
        first.draft.type("<p>first typed</p>")
        val second = Open(this, openedNote("<p>second</p>", noteId = noteTwo))
        second.draft.type("<p>second typed</p>")
        first.saver.close()
        wait(1000)
        assertEquals(
            mapOf(noteOne to "<p>first typed</p>", noteTwo to "<p>second typed</p>"),
            store.writes.associate { it.noteId to it.opened().content },
        )
    }

    @Test
    fun `edits after closing are ignored`() = runTest {
        val note = open("<p>a</p>")
        note.saver.close()
        note.draft.type("<p>ab</p>")
        note.saver.title = "late"
        wait(30_000)
        assertTrue(store.writes.isEmpty())
    }

    @Test
    fun `nothing is written without this user's own live key`() = runTest {
        val wiped = fakeKey().apply { wipe() }
        for (keys in listOf(null, HeldKeys(wiped, ownUser), HeldKeys(fakeKey(9), stranger))) {
            held = keys
            val note = open("<p>a</p>")
            note.draft.type("<p>ab</p>")
            wait(1000)
            assertFalse(note.saver.flush())
            assertTrue(store.writes.isEmpty())
            assertEquals(failedWith(SaveFailure.LOCKED), note.saver.state.value)
            assertTrue(note.saver.hasUnsavedWords())
        }
    }

    @Test
    fun `another user's store gets nothing`() = runTest {
        val theirs = RecordingNoteStore(stranger)
        val note = open("<p>a</p>", store = theirs)
        note.draft.type("<p>ab</p>")
        assertFalse(note.saver.close())
        assertTrue(theirs.writes.isEmpty())
        assertEquals(failedWith(SaveFailure.WRITE_FAILED), note.saver.state.value)
    }

    @Test
    fun `a note over the web's limits is not written and stays on screen`() = runTest {
        val note = open("<p>a</p>")
        note.saver.title = "é".repeat(201)
        wait(1000)
        assertEquals(failedWith(SaveFailure.TITLE_TOO_LONG), note.saver.state.value)
        note.saver.title = "ok"
        note.draft.type("x".repeat(NoteValidation.MAX_CONTENT_LENGTH + 1))
        wait(1000)
        assertEquals(failedWith(SaveFailure.CONTENT_TOO_LONG), note.saver.state.value)
        note.draft.type("<p>\uD83D</p>")
        wait(1000)
        assertEquals(failedWith(SaveFailure.BROKEN_CHARACTER), note.saver.state.value)
        assertTrue(store.writes.isEmpty())
        assertTrue(note.saver.hasUnsavedWords())
    }

    // When it writes

    @Test
    fun `saves 800 ms after the last edit`() = runTest {
        val note = open("<p>a</p>")
        note.draft.type("<p>ab</p>")
        wait(500)
        note.draft.type("<p>abc</p>")
        wait(799)
        assertTrue(store.writes.isEmpty())
        wait(1)
        assertEquals(listOf(NoteText("Fake title", "<p>abc</p>")), saved)
        assertEquals(SAVED_AT, store.writes.single().savedAt)
        assertEquals(AutosaveState.SavedOnDevice, note.saver.state.value)
        assertFalse(note.saver.hasUnsavedWords())
    }

    @Test
    fun `steady typing still saves every ten seconds`() = runTest {
        val note = open("<p>a</p>")
        repeat(25) {
            note.draft.type("<p>${"x".repeat(it + 1)}</p>")
            wait(500)
        }
        assertEquals(1, store.writes.size)
    }

    @Test
    fun `steady typing with a keyboard that always composes saves at the next space`() = runTest {
        val note = open("<p>a</p>")
        repeat(21) {
            note.draft.compose("<p>${"x".repeat(it + 1)}</p>")
            wait(500)
        }
        assertTrue(store.writes.isEmpty())
        note.draft.endWord()
        assertEquals(1, store.writes.size)
    }

    @Test
    fun `leaving saves the word the keyboard still held, once`() = runTest {
        for (leave in listOf(NoteAutosaver::flush, NoteAutosaver::close, NoteAutosaver::retry)) {
            store.writes.clear()
            val note = open("<p>a</p>")
            note.draft.compose("<p>a last</p>")
            wait(1000)
            assertTrue(leave(note.saver))
            assertEquals(listOf(NoteText("Fake title", "<p>a last</p>")), saved)
            wait(30_000)
            assertEquals(1, store.writes.size)
        }
    }

    @Test
    fun `a new title saves the stored body unchanged`() = runTest {
        val note = open("<h2>Head</h2>", title = "Old")
        note.saver.title = "New"
        wait(1000)
        assertEquals(listOf(NoteText("New", "<h2>Head</h2>")), saved)
    }

    @Test
    fun `clearing a note while staying on it is saved, and so is an empty body under a title`() = runTest {
        val cleared = open("<p>words</p>", title = "")
        cleared.draft.type("<p></p>")
        wait(1000)
        val titled = open("<p>words</p>", title = "Kept")
        titled.draft.type("<p></p>")
        titled.saver.close()
        assertEquals(listOf(NoteText("", "<p></p>"), NoteText("Kept", "<p></p>")), saved)
    }

    @Test
    fun `a new note is created once and then updated`() = runTest {
        val note = Open(this, NoteForEditing.new(ownUser))
        store.failure = IllegalStateException("fake disk full")
        note.draft.type("<p>a</p>")
        wait(1000)
        store.failure = null
        note.draft.type("<p>ab</p>")
        wait(1000)
        note.draft.type("<p>abc</p>")
        wait(1000)
        assertEquals(listOf(true, false), store.writes.map { it.isNew })
        assertEquals(1, store.writes.distinctBy { it.noteId }.size)
    }

    // After a failure

    @Test
    fun `a failed write keeps the words and a retry writes once`() = runTest {
        val note = open("<p>a</p>")
        store.failure = IllegalStateException("fake disk full")
        note.draft.type("<p>ab</p>")
        wait(1000)
        assertEquals(failedWith(SaveFailure.WRITE_FAILED), note.saver.state.value)
        assertTrue(note.saver.hasUnsavedWords())
        store.failure = null
        assertTrue(note.saver.retry())
        assertTrue(note.saver.retry())
        assertTrue(note.saver.close())
        assertEquals(listOf(NoteText("Fake title", "<p>ab</p>")), saved)
    }

    @Test
    fun `undoing back to what is stored after a failure writes nothing and clears the failure`() = runTest {
        val note = open("<p>a</p>")
        store.failure = IllegalStateException("fake disk full")
        note.draft.type("<p>ab</p>")
        wait(1000)
        store.failure = null
        note.draft.type("<p>a</p>")
        wait(1000)
        assertTrue(store.writes.isEmpty())
        assertEquals(AutosaveState.Idle, note.saver.state.value)
    }

    // Another device's copy

    @Test
    fun `an outside copy is adopted only with nothing unsaved, and is not saved back`() = runTest {
        val note = open("<p>a</p>")
        note.draft.type("<p>ab</p>")
        assertFalse(note.saver.adopt("Theirs", "<p>theirs</p>"))
        wait(1000)
        assertEquals(1, store.writes.size)

        val other = Open(this, openedNote("<p>a</p>", noteId = noteTwo))
        assertTrue(other.saver.adopt("Theirs", "<p>theirs</p>"))
        assertEquals("Theirs", other.saver.title)
        wait(30_000)
        assertEquals(1, store.writes.size)
        // A new title keeps their body.
        other.saver.title = "Mine"
        wait(1000)
        assertEquals(NoteText("Mine", "<p>theirs</p>"), saved.last())
    }

    // Lock and sign-out

    @Test
    fun `saved is said only while the words on screen are the stored ones`() = runTest {
        val note = open("<p>a</p>")
        fun isSaved() = note.saver.isSaved
        assertTrue(isSaved())
        note.draft.type("<p>ab</p>")
        assertFalse(isSaved())
        wait(800)
        assertTrue(isSaved())
        // The second save is the same state, and is told all the same.
        note.saver.title = "x"
        assertFalse(isSaved())
        assertEquals(AutosaveState.SavedOnDevice, note.saver.state.value)
        wait(800)
        assertTrue(isSaved())

        store.failure = IllegalStateException("fake disk full")
        note.draft.type("<p>abc</p>")
        wait(800)
        assertFalse(isSaved())
        note.draft.type("<p>ab</p>")
        wait(800)
        assertTrue(isSaved())
        assertTrue(note.saver.adopt("New", "<p>new</p>"))
        assertTrue(isSaved())
        // An emptied note is left alone on the way out, so the store still has other words.
        note.saver.title = ""
        note.draft.type("<p></p>")
        assertTrue(note.saver.flush())
        assertFalse(isSaved())
    }

    @Test
    fun `words that no edit was told of are not called saved`() = runTest {
        val note = open("<p>a</p>")
        note.draft.onEdit = {}
        note.draft.type("<p>ab</p>")
        assertFalse(note.saver.isSaved)
        assertTrue(note.saver.flush())
        assertTrue(note.saver.isSaved)
        assertEquals("<p>ab</p>", saved.single().content)
    }

    @Test
    fun `a save that waited for a word comes when the word is ended for another reason, and no other does`() = runTest {
        val note = open("<p>a</p>")
        note.draft.compose("<p>a half</p>")
        note.draft.onEdit = {}
        // Not due yet: its time is still to come.
        note.saver.wordEnded()
        wait(800)
        assertTrue(store.writes.isEmpty())
        note.draft.endWord()
        note.saver.wordEnded()
        assertEquals("<p>a half</p>", saved.single().content)
        note.saver.wordEnded()
        assertEquals(1, store.writes.size)

        val closed = open("<p>a</p>")
        closed.draft.compose("<p>ab</p>")
        wait(800)
        closed.saver.close()
        val count = store.writes.size
        closed.draft.compose("<p>abc</p>")
        closed.saver.wordEnded()
        assertEquals(count, store.writes.size)
    }

    @Test
    fun `words an earlier screen could not save come back as an edit, once`() = runTest {
        store.failure = IllegalStateException("fake disk full")
        val first = open("<p>a</p>")
        assertNull(first.saver.unsavedWords())
        first.draft.type("<p>ab</p>")
        first.saver.title = "x"
        assertFalse(first.saver.close())
        val words = assertNotNull(first.saver.unsavedWords())
        assertEquals(NoteText("x", "<p>ab</p>"), words)

        store.failure = null
        val second = open("<p>a</p>")
        // The editor shows them as its own starting text, and has nothing new to give.
        second.saver.restore(words)
        assertTrue(second.saver.hasUnsavedWords())
        wait(800)
        assertEquals(listOf(words), saved)
        assertNull(second.saver.unsavedWords())
        assertTrue(second.saver.close())
        assertEquals(1, store.writes.size)
    }

    @Test
    fun `a lock saves the last word before the key is wiped`() = runTest {
        val key: MasterKey = fakeKey()
        val holder = VaultKeyHolder().apply { hold(key, ownUser) }
        val note = openedNote("<p>a</p>")
        val draft = FakeDraft(note)
        val saver = NoteAutosaver(note, draft, store, holder::held, backgroundScope)
        draft.onEdit = saver::edited
        val watch = holder.observeBeforeClear { saver.flush() }

        draft.compose("<p>a last</p>")
        holder.clear()
        assertTrue(key.isWiped)
        assertEquals(listOf("<p>a last</p>"), saved.map { it.content })

        // After the wipe nothing more is written.
        draft.type("<p>a last word</p>")
        wait(30_000)
        assertEquals(1, store.writes.size)
        assertEquals(failedWith(SaveFailure.LOCKED), saver.state.value)
        watch.close()
    }

    @Test
    fun `the key is wiped even when saving throws, and a closed or keyless watch does not run`() {
        val key = fakeKey()
        val holder = VaultKeyHolder()
        var runs = 0
        val watch = holder.observeBeforeClear { runs++ }
        holder.clear()
        assertEquals(0, runs)
        holder.hold(key, ownUser)
        holder.observeBeforeClear { throw OutOfMemoryError("fake") }
        assertFailsWith<OutOfMemoryError> { holder.clear() }
        assertTrue(key.isWiped)
        assertEquals(null, holder.held)
        assertEquals(1, runs)
        watch.close()
        holder.hold(fakeKey(), ownUser)
        assertFailsWith<OutOfMemoryError> { holder.clear() }
        assertEquals(1, runs)
    }

    @Test
    fun `blank is the web's blank`() {
        for (html in listOf("", "<p></p>", "<p></p><p> </p>\n<p><br></p><p><br/></p><p><br /></p>", "<p></p>".repeat(50_000))) {
            assertTrue(NoteAutosaver.isBlank(" \uFEFF", html))
        }
        assertFalse(NoteAutosaver.isBlank("t", "<p></p>"))
        for (html in listOf("<p>a</p>", "<h1></h1>", "<ul><li><p></p></li></ul>", "<hr>", "<p>&nbsp;</p>")) {
            assertFalse(NoteAutosaver.isBlank("", html), html)
        }
    }

    @Test
    fun `an observer that throws does not stop the others, or keep the key`() {
        val holder = VaultKeyHolder()
        val key = fakeKey()
        holder.hold(key, ownUser)
        val order = mutableListOf<String>()
        holder.onCleared = { order += "cleared" }
        holder.observeBeforeClear { order += "first"; error("first") }
        holder.observeBeforeClear { order += if (holder.held != null) "second, key held" else "second, no key"; error("second") }
        holder.observeBeforeClear { order += "third" }

        val failure = assertFailsWith<IllegalStateException> { holder.clear() }
        assertEquals("first", failure.message)
        assertEquals(listOf("second"), failure.suppressed.map { it.message })
        assertEquals(listOf("first", "second, key held", "third", "cleared"), order)
        assertEquals(null, holder.held)

        // Nothing is held now, so nothing runs before the next clear.
        holder.clear()
        assertEquals(listOf("cleared"), order.drop(4))
    }
}
