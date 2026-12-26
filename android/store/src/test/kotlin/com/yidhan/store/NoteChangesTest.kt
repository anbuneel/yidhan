package com.yidhan.store

import com.yidhan.core.session.HeldKeys
import com.yidhan.core.store.SAVED_AT
import com.yidhan.core.store.StarterNotes
import com.yidhan.core.store.TestAccountSetting
import com.yidhan.core.store.fakeKey
import com.yidhan.core.store.fakeWrite
import com.yidhan.core.store.noteOne
import com.yidhan.core.store.noteTwo
import com.yidhan.core.store.opened
import com.yidhan.core.store.ownUser
import com.yidhan.core.sync.SchemaCompatibility
import com.yidhan.core.sync.SchemaGate
import com.yidhan.store.ChangeRefusedException.Reason
import com.yidhan.store.sync.isoTime
import com.yidhan.store.sync.markInConflict
import com.yidhan.store.sync.queuedOperations
import com.yidhan.store.sync.tagId
import java.time.Instant
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** Pin, trash, tags and starter notes on this device, before anything is sent. */
class NoteChangesTest {
    private val driver = jvmDriver().also { it.storeSynced("T", "<p>x</p>") }
    private val gate = SchemaGate()
    private val store = database(driver, gate = gate)
    private val row get() = store.note(noteOne)!!

    private val changes = listOf<Pair<String, LocalNoteDatabase.() -> Unit>>(
        "pin" to { setPinned(noteOne, true, 5000) },
        "trash" to { moveToTrash(noteOne, 5000) },
        "restore" to { restoreFromTrash(noteOne, 5000) },
        "delete" to { deletePermanently(noteOne, 5000) },
        "delete all" to { deletePermanently(listOf(noteOne), 5000) },
        "tag" to { addTag(tagId(1), noteOne, 5000) },
        "untag" to { removeTag(tagId(1), noteOne, 5000) },
        "new tag" to { createTag("Work", 5000) },
        "rename" to { renameTag(tagId(1), "Work", 5000) },
        "delete tag" to { deleteTag(tagId(1), 5000) },
        "starter notes" to { addStarterNotes(emptyList()) },
    )

    private fun everything() = listOf("notes", "tags", "noteTags", "syncQueue", "noteConflicts").map { driver.column("SELECT count(*) FROM $it") }

    private fun refused(reason: Reason, change: LocalNoteDatabase.() -> Unit) {
        val before = everything() to store.note(noteOne)
        assertEquals(reason, assertFailsWith<ChangeRefusedException> { store.change() }.reason)
        assertEquals(before, everything() to store.note(noteOne))
    }

    // Where nothing is written

    @Test
    fun `every change asks whether it may write`() {
        val closed = database(driver, setting = TestAccountSetting(null))
        gate.compatibility = SchemaCompatibility.DatabaseBehind(0, 1)
        val before = everything()
        for ((name, change) in changes) {
            assertEquals(LocalStoreException.Reason.EDITING_NOT_ALLOWED, assertFailsWith<LocalStoreException>(name) { closed.change() }.reason, name)
            assertEquals(LocalStoreException.Reason.DATABASE_BEHIND, assertFailsWith<LocalStoreException>(name) { store.change() }.reason, name)
        }
        assertEquals(before, everything())
    }

    @Test
    fun `a change with nothing to change writes and queues nothing`() {
        val before = row
        assertFalse(store.setPinned(noteOne, false, 5000))
        assertFalse(store.restoreFromTrash(noteOne, 5000))
        assertFalse(store.removeTag(tagId(1), noteOne, 5000))
        assertFalse(store.deleteTag(tagId(1), 5000))
        assertFalse(store.deletePermanently(noteTwo, 5000))
        assertEquals(before, row)
        assertEquals(emptyList(), store.queueEntries())

        assertTrue(store.moveToTrash(noteOne, 5000))
        assertFalse(store.moveToTrash(noteOne, 6000))
        assertEquals(5000, row.deletedAt)
        assertEquals(1, store.queueEntries().size)
    }

    @Test
    fun `a note that is not here, or is in the trash, or is not, refuses what is not for it`() {
        for (change in listOf<LocalNoteDatabase.() -> Unit>(
            { setPinned(noteTwo, true, 5000) }, { moveToTrash(noteTwo, 5000) }, { restoreFromTrash(noteTwo, 5000) }, { addTag(tagId(1), noteTwo, 5000) },
        )) refused(Reason.NOTE_MISSING, change)
        refused(Reason.NOTE_NOT_IN_TRASH) { deletePermanently(noteOne, 5000) }
        refused(Reason.TAG_MISSING) { addTag(tagId(1), noteOne, 5000) }
        refused(Reason.TAG_MISSING) { renameTag(tagId(1), "Work", 5000) }
        store.moveToTrash(noteOne, 5000)
        refused(Reason.NOTE_IN_TRASH) { setPinned(noteOne, true, 5000) }
        refused(Reason.NOTE_IN_TRASH) { addTag(tagId(1), noteOne, 5000) }
    }

    /** It would take the other device's version too. */
    @Test
    fun `a note in conflict is not deleted for good, alone or with others`() {
        store.apply(fakeWrite("Two", "<p>y</p>", isNew = true, noteId = noteTwo))
        for (id in listOf(noteOne, noteTwo)) store.moveToTrash(id, 5000)
        store.markInConflict(noteOne, null, 5000)
        refused(Reason.NOTE_IN_CONFLICT) { deletePermanently(noteOne, 6000) }
        val before = row
        assertEquals(listOf(noteOne), store.deletePermanently(listOf(noteTwo, noteOne), 6000))
        assertEquals(before, row)
        assertNotNull(store.conflict(noteOne))
        assertNull(store.note(noteTwo))
        assertEquals(listOf(noteTwo.value), store.queueEntries().filter { it.operation == QueueOperation.DELETE }.map { it.entityId })
    }

    @Test
    fun `a change that fails at its queue entry changes no row`() {
        val tag = store.createTag("Work", 4000)
        store.addTag(tag, noteOne, 4000)
        driver.run("CREATE TRIGGER refuse BEFORE INSERT ON syncQueue BEGIN SELECT RAISE(ABORT, 'fake disk full'); END")
        val before = listOf(row, store.tags(), store.tagLinks(noteOne), store.queueEntries())
        for (change in listOf<LocalNoteDatabase.() -> Unit>(
            { setPinned(noteOne, true, 5000) }, { moveToTrash(noteOne, 5000) }, { createTag("Job", 5000) }, { renameTag(tag, "Job", 5000) },
            { removeTag(tag, noteOne, 5000) }, { deleteTag(tag, 5000) },
        )) assertFailsWith<Exception> { store.change() }
        assertEquals(before, listOf(row, store.tags(), store.tagLinks(noteOne), store.queueEntries()))
    }

    // Pin and trash

    @Test
    fun `a pin, a trash and a restore move the date, touch no words and queue one change each`() {
        val before = row
        assertTrue(store.setPinned(noteOne, true, 5000))
        assertEquals(before.copy(pinned = true, updatedAt = 5000, localUpdatedAt = 5000, syncStatus = SyncStatus.PENDING), row)
        store.setPinned(noteOne, false, 5500)
        store.setPinned(noteOne, true, 5600)
        store.moveToTrash(noteOne, 6000)
        assertEquals(6000, row.deletedAt)
        assertEquals(listOf("{\"pinned\":true}", "{\"deletedAt\":\"${isoTime(6000)}\"}"), store.queueEntries().map { it.payload })
        assertTrue(store.restoreFromTrash(noteOne, 7000))
        assertNull(row.deletedAt)
        assertEquals(listOf(QueueOperation.PIN, QueueOperation.RESTORE), store.queuedOperations())
        assertEquals(before.contentHash to before.serverUpdatedAtRaw, row.contentHash to row.serverUpdatedAtRaw)
    }

    @Test
    fun `is gone with its stored words when the note is deleted here for good, and leaves the other note's alone`() {
        store.apply(fakeWrite("T", "<p>two</p>", noteTwo, isNew = true))
        val tag = store.createTag("Work", 4000)
        for (note in listOf(noteOne, noteTwo)) store.addTag(tag, note, 4000)
        driver.run("INSERT INTO noteConflicts (noteId, serverDeleted, detectedAt) VALUES ('$noteOne', 1, 1), ('$noteTwo', 1, 1)")
        store.apply(fakeWrite("T", "<p>edited</p>"))
        store.moveToTrash(noteOne, 5000)
        assertTrue(store.deletePermanently(noteOne, 6000))
        assertNull(store.note(noteOne))
        assertNull(store.conflict(noteOne))
        assertEquals(emptyList(), store.tagLinks(noteOne))
        assertEquals(
            listOf("create $noteTwo", "create $tag", "add_tag $noteTwo:$tag", "delete $noteOne"),
            store.queueEntries().map { "${it.operation.stored} ${it.entityId}" },
        )
        assertNotNull(store.conflict(noteTwo))
        assertEquals(1, store.tagLinks(noteTwo).size)
    }

    // Tags

    @Test
    fun `a tag's name is trimmed, 1 to 20 characters, and its own`() {
        val tag = store.createTag("  Work\u00A0", 5000)
        assertEquals("Work" to "stone", store.tag(tag)!!.run { name to color })
        refused(Reason.TAG_NAME_EMPTY) { createTag(" \uFEFF", 5000) }
        refused(Reason.TAG_NAME_TOO_LONG) { createTag("x".repeat(21), 5000) }
        // Counted as JavaScript counts: each of these is two.
        refused(Reason.TAG_NAME_TOO_LONG) { createTag("\uD83D\uDE00".repeat(11), 5000) }
        refused(Reason.TAG_NAME_TAKEN) { createTag("wORK", 5000) }
        val other = store.createTag("x".repeat(20), 5000)
        refused(Reason.TAG_NAME_TAKEN) { renameTag(other, "WORK ", 5000) }
        assertTrue(store.renameTag(tag, "WORK", 6000))
        assertFalse(store.renameTag(tag, " WORK ", 7000))
        assertEquals("{\"name\":\"WORK\",\"color\":\"stone\"}", store.queueEntries().last().payload)
    }

    @Test
    fun `tagging a note leaves its date and its state, and the last choice is what is queued`() {
        val tag = store.createTag("Work", 4000)
        val before = row
        assertTrue(store.addTag(tag, noteOne, 5000))
        assertFalse(store.addTag(tag, noteOne, 5100))
        assertEquals(1, store.tagLinks(noteOne).size)
        assertTrue(store.removeTag(tag, noteOne, 5200))
        assertEquals(before, row)
        val queued = store.queueEntries().last()
        assertEquals("remove_tag {\"noteId\":\"$noteOne\",\"tagId\":\"$tag\"}", "${queued.operation.stored} ${queued.payload}")
        assertEquals(2, store.queueEntries().size)
    }

    @Test
    fun `drops the note links of a deleted tag, and no others`() {
        val (tag, other) = listOf("Work", "Job").map { store.createTag(it, 4000) }
        for (each in listOf(tag, other)) store.addTag(each, noteOne, 4000)
        assertTrue(store.deleteTag(tag, 5000))
        assertEquals(listOf(other.value), store.tagLinks(noteOne).map { it.tagId })
        assertEquals(
            listOf("create $other", "add_tag $noteOne:$other", "delete $tag"),
            store.queueEntries().map { "${it.operation.stored} ${it.entityId}" },
        )
    }

    // Starter notes

    private fun starters() = StarterNotes.prepare(HeldKeys(fakeKey(), ownUser), SAVED_AT)

    @Test
    fun `starter notes are only for an empty store`() {
        assertFalse(store.addStarterNotes(starters()))
        assertEquals(emptyList(), store.queueEntries())
        // No note, but a delete that has not gone yet.
        store.moveToTrash(noteOne, 5000)
        store.deletePermanently(noteOne, 6000)
        assertFalse(store.addStarterNotes(starters()))
        assertEquals(listOf(QueueOperation.DELETE), store.queuedOperations())
    }

    @Test
    fun `starter notes are stored and queued, all of them or none`() {
        val driver = jvmDriver()
        val empty = database(driver)
        driver.run("CREATE TRIGGER refuse BEFORE INSERT ON syncQueue WHEN NEW.operation = 'pin' BEGIN SELECT RAISE(ABORT, 'fake disk full'); END")
        assertFailsWith<Exception> { empty.addStarterNotes(starters()) }
        assertEquals(listOf("0"), driver.column("SELECT count(*) FROM notes"))
        driver.run("DROP TRIGGER refuse")

        val notes = starters()
        assertTrue(empty.addStarterNotes(notes))
        assertEquals(listOf(QueueOperation.CREATE, QueueOperation.PIN, QueueOperation.CREATE), empty.queuedOperations())
        val rows = notes.map { empty.note(it.write.noteId)!! }
        assertEquals(listOf(true, false), rows.map { it.pinned })
        assertEquals(listOf(SAVED_AT, SAVED_AT + 1), rows.map { it.updatedAt })
        assertEquals("Welcome to Yidhan", rows[0].fields.opened(notes[0].write.noteId).title)
        assertFalse(empty.addStarterNotes(starters()))
    }

    // The trash

    @Test
    fun `the trash is read from its 30th day on, the last one first, and the library never has it`() {
        store.apply(fakeWrite("Two", "<p>y</p>", isNew = true, noteId = noteTwo))
        val day = 86_400_000L
        store.moveToTrash(noteOne, 100 * day)
        store.moveToTrash(noteTwo, 101 * day)
        fun faded(at: Long) = store.fadedRows(Instant.ofEpochMilli(at)).notes.map { it.id }
        assertEquals(listOf(noteTwo, noteOne), faded(130 * day))
        assertEquals(listOf(noteTwo), faded(130 * day + 1))
        assertEquals(emptyList(), faded(131 * day + 1))
        assertEquals(emptyList(), store.libraryRows().notes)
        // Nothing here deletes an old one.
        assertNotNull(store.note(noteOne))
    }

    @Test
    fun `deleting many deletes only those in the trash`() {
        store.apply(fakeWrite("Two", "<p>y</p>", isNew = true, noteId = noteTwo))
        store.moveToTrash(noteTwo, 5000)
        assertEquals(emptyList(), store.deletePermanently(listOf(noteOne, noteTwo, tagId(9)), 6000))
        assertNotNull(store.note(noteOne))
        assertNull(store.note(noteTwo))
        store.deletePermanently(listOf(noteOne, noteTwo), 7000)
        assertEquals(1, store.queueEntries().count { it.operation == QueueOperation.DELETE })
    }
}
