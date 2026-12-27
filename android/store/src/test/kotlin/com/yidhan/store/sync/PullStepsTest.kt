package com.yidhan.store.sync

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.uuid
import com.yidhan.core.store.fakeWrite
import com.yidhan.core.store.noteOne
import com.yidhan.core.store.noteTwo
import com.yidhan.store.StoredNoteRow
import com.yidhan.store.SyncStatus
import com.yidhan.store.addTag
import com.yidhan.store.createTag
import com.yidhan.store.deletePermanently
import com.yidhan.store.deleteTag
import com.yidhan.store.moveToTrash
import com.yidhan.store.removeTag
import com.yidhan.store.run
import com.yidhan.store.setPinned
import java.time.Instant
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.test.runTest

/**
 * A pull stores its rows in many transactions, so that a save and a tap do not wait for all of it.
 * The reader can then change anything between two of them. Here each step is one row.
 */
class PullStepsTest {
    private val devices = TwoDevices()
    private val store get() = devices.store
    private val server get() = devices.server

    private fun note(number: Int) = uuid("a0e1d2c3-dddd-4bbb-8ccc-%012d".format(number))

    /** Runs [change] once, after step [after] of the next pull. */
    private fun between(after: Int, change: () -> Unit) {
        var steps = 0
        store.betweenSteps = { if (++steps == after) change() }
    }

    private fun others(count: Int) = (1..count).forEach { devices.otherDeviceMakes(id = note(it)) }

    @Test
    fun `an edit, a pin, a trash and a delete between two steps are kept, and the pull does not write over them`() = runTest {
        others(4)
        devices.pull()
        val changes = listOf<(LowercaseUuid) -> Unit>(
            { devices.edit(id = it) }, { store.setPinned(it, true, devices.now()) }, { store.moveToTrash(it, devices.now()) },
            { store.moveToTrash(it, devices.now()); store.deletePermanently(it, devices.now()) },
        )
        // The oldest change, so the first step stores this one alone.
        devices.otherDeviceMakes(id = noteTwo)
        for (number in 1..4) devices.otherDeviceWrites("<p>newer</p>", note(number))
        var changed = emptyList<StoredNoteRow?>()
        between(1) {
            changes.forEachIndexed { index, change -> change(note(index + 1)) }
            changed = (1..4).map { store.note(note(it)) }
        }
        devices.pull()
        assertEquals(changed, (1..4).map { store.note(note(it)) })
        assertNotNull(store.note(noteTwo))
        store.betweenSteps = {}

        // Nothing was passed over: the rows that were left come again.
        server.requests.clear()
        devices.pull()
        val since = server.requests.single { it.name == "notes" }.id
        assertTrue(server.notes(Instant.parse(since)).map { it.id }.containsAll((1..4).map(::note)))
        // The edit was over words the reader had not seen all of.
        assertEquals(1, devices.sync().conflicts)
        assertEquals(SyncStatus.CONFLICT, store.note(note(1))!!.syncStatus)
    }

    @Test
    fun `a note the server lost stays when it is edited before its step`() = runTest {
        others(3)
        devices.pull()
        (1..3).forEach { server.remove(note(it)) }
        between(1) { (1..3).forEach { id -> if (store.note(note(id)) != null) devices.edit(id = note(id)) } }
        assertEquals(1, devices.pull().deletedNotes)
        assertEquals(2, (1..3).count { store.note(note(it)) != null })
    }

    /** Its conflict can go with it, or end with a choice, before the step that would call it deleted. */
    @Test
    fun `a note in conflict that is deleted or settled between two steps stays as the reader left it`() = runTest {
        others(3)
        devices.pull()
        for (number in 1..3) {
            devices.edit(id = note(number))
            devices.otherDeviceWrites("<p>newer</p>", note(number))
        }
        assertEquals(3, devices.sync().conflicts)
        (1..3).forEach { server.remove(note(it)) }
        between(1) {
            // The first step called one of them deleted. Which one is not for this test to say.
            val (first, second) = (1..3).map(::note).filter { !store.conflict(it)!!.serverDeleted }
            store.removeNoteHere(first)
            devices.driver.run("UPDATE notes SET syncStatus = 'pending' WHERE id = '$second'")
            devices.driver.run("DELETE FROM noteConflicts WHERE noteId = '$second'")
        }
        assertEquals(0, devices.pull().deletedNotes)
        assertEquals(
            listOf(null, SyncStatus.CONFLICT, SyncStatus.PENDING).map { "$it" }.sorted(),
            (1..3).map { "${store.note(note(it))?.syncStatus}" }.sorted(),
        )
        assertEquals(listOf(true), (1..3).mapNotNull { store.conflict(note(it))?.serverDeleted })
    }

    @Test
    fun `a tag put on a note, taken off or deleted between two steps stays as the reader left it`() = runTest {
        others(3)
        val (one, two, three) = listOf("One", "Two", "Three").mapIndexed { index, name -> tagId(index + 1).also { devices.otherDeviceSetsTag(it, name) } }
        devices.otherDeviceLinks(note(1), one)
        devices.pull()
        for (link in listOf(note(2) to one, note(3) to two, note(3) to three)) devices.otherDeviceLinks(link.first, link.second)
        // The newest note is read each time, in one step. The links come next.
        between(1) {
            store.addTag(one, note(2), devices.now())
            store.removeTag(one, note(1), devices.now())
            store.addTag(three, note(3), devices.now())
            store.deleteTag(two, devices.now())
        }
        devices.pull()
        store.betweenSteps = {}
        fun tags(number: Int) = store.tagLinks(note(number)).map { it.tagId }
        assertEquals(listOf(emptyList(), listOf(one.value), listOf(three.value)), (1..3).map(::tags))
        assertNull(store.tag(two))
        devices.sync()
        devices.pull()
        assertEquals(setOf("${note(2)}:$one", "${note(3)}:$three"), server.links)
        assertEquals(listOf(emptyList(), listOf(one.value), listOf(three.value)), (1..3).map(::tags))
    }

    @Test
    fun `a pull that ends in the middle moves no cursor, and the next one brings the rest`() = runTest {
        others(3)
        devices.otherDeviceSetsTag(tagId(1), "Work")
        devices.otherDeviceLinks(note(3), tagId(1))
        between(2) { error("the app was ended") }
        assertFailsWith<IllegalStateException> { devices.pull() }
        assertEquals(2, (1..3).count { store.note(note(it)) != null })
        assertNull(store.notesCursor())
        assertFalse(store.hasWholeLibrary())
        store.betweenSteps = {}
        assertEquals(1, devices.pull().pulledNotes)
        assertEquals(1, store.tagLinks(note(3)).size)
        assertTrue(store.hasWholeLibrary())
    }

    @Test
    fun `a pull lets go of the database after each step, and does more than one row in it`() = runTest {
        others(40)
        var steps = 0
        store.betweenSteps = { steps++ }
        store.pullStepNanos = Long.MAX_VALUE
        devices.pull()
        assertEquals(1, steps)
        store.pullStepNanos = 0
        for (number in 1..40) devices.otherDeviceWrites(id = note(number))
        steps = 0
        devices.pull()
        assertEquals(40, steps)
    }

    @Test
    fun `a new note between two steps is not taken for one the server lost`() = runTest {
        others(2)
        between(1) { store.apply(fakeWrite("t", HERE, noteOne, isNew = true, at = devices.now())) }
        assertEquals(0, devices.pull().deletedNotes)
        assertEquals(HERE, devices.localText)
        val tag = store.createTag("New", devices.now())
        devices.pull()
        assertNotNull(store.tag(tag))
    }
}
