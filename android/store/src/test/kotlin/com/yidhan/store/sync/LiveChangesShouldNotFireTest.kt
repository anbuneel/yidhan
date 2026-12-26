package com.yidhan.store.sync

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.ServerNoteTagRow
import com.yidhan.core.store.TestAccountSetting
import com.yidhan.core.store.noteOne
import com.yidhan.core.store.noteTwo
import com.yidhan.core.store.stranger
import com.yidhan.core.sync.LiveEvent
import com.yidhan.core.sync.PullServer
import com.yidhan.core.sync.SchemaCompatibility
import com.yidhan.core.sync.SchemaGate
import com.yidhan.core.sync.SessionEndedException
import com.yidhan.store.LocalStoreException
import com.yidhan.store.LocalStoreException.Reason
import com.yidhan.store.QueueOperation
import com.yidhan.store.SyncStatus
import com.yidhan.store.addTag
import com.yidhan.store.createTag
import com.yidhan.store.database
import com.yidhan.store.deletePermanently
import com.yidhan.store.everything
import com.yidhan.store.moveToTrash
import com.yidhan.store.removeTag
import com.yidhan.store.renameTag
import com.yidhan.store.restoreFromTrash
import com.yidhan.store.run
import com.yidhan.store.setPinned
import java.time.Instant
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/**
 * What a change that comes live must leave alone (`src/services/realtimeConflicts.test.ts`,
 * `SyncRealtimeShouldNotFireTests.swift`).
 */
@OptIn(ExperimentalCoroutinesApi::class)
class LiveChangesShouldNotFireTest {
    private val devices = TwoDevices()
    private val store get() = devices.store
    private val server get() = devices.server

    private suspend fun changesNothing(message: String? = null, deliver: suspend () -> List<Boolean> = { devices.live() }) {
        val before = devices.driver.everything()
        val changed = deliver()
        assertTrue(changed.isNotEmpty(), message)
        assertEquals(changed.map { false }, changed, message)
        assertEquals(before, devices.driver.everything(), message)
    }

    // The echo of this device's own change

    @Test
    fun `an echo of every kind of change queues nothing and changes nothing`() = runTest {
        devices.create()
        val tag = store.createTag("Work", devices.now())
        store.addTag(tag, noteOne, devices.now())
        devices.sync()
        devices.edit()
        store.setPinned(noteOne, true, devices.now())
        store.renameTag(tag, "Job", devices.now())
        devices.sync()
        store.moveToTrash(noteOne, devices.now())
        devices.sync()
        store.restoreFromTrash(noteOne, devices.now())
        store.removeTag(tag, noteOne, devices.now())
        devices.sync()
        // The dates here come from the last answers, but for a display date only a pull settles.
        devices.pull()
        assertEquals(9, server.changes.size)
        changesNothing()
        assertEquals(emptyList(), store.queueEntries())
    }

    @Test
    fun `an echo of a note deleted here does not bring it back, before or after the delete is sent`() = runTest {
        devices.synced()
        store.moveToTrash(noteOne, devices.now())
        devices.sync()
        store.deletePermanently(noteOne, devices.now())
        changesNothing("the echo of the trash")
        devices.sync()
        changesNothing("the echo of the delete")
        assertNull(store.note(noteOne))
    }

    @Test
    fun `does not take this device's own echo over newer words`() = runTest {
        devices.synced()
        devices.edit("<p>one</p>")
        devices.sync()
        devices.edit("<p>one two</p>")
        changesNothing()
        assertEquals("<p>one two</p>", devices.localText)
        assertEquals(DrainResult(processed = 1), devices.sync())
        assertEquals("<p>one two</p>", devices.serverText)
    }

    @Test
    fun `an echo of the trash does not undo a restore that waits, nor one that was sent`() = runTest {
        devices.synced()
        store.moveToTrash(noteOne, devices.now())
        devices.sync()
        store.restoreFromTrash(noteOne, devices.now())
        val echo = server.changes.toList()
        changesNothing()
        devices.sync()
        devices.edit()
        // Words wait now, and the note was in the trash in that row. It is still no conflict.
        changesNothing { devices.live(echo) }
        assertNull(devices.local.deletedAt)
    }

    // Unsent words

    @Test
    fun `leaves the words alone, and the next sync raises the conflict`() {
        for (status in listOf("pending", "blocked")) runTest {
            val devices = TwoDevices().apply { synced() }
            devices.edit()
            devices.driver.run("UPDATE syncQueue SET status = '$status'")
            devices.otherDeviceWrites()
            val before = devices.driver.everything()
            assertEquals(listOf(false), devices.live())
            assertEquals(before, devices.driver.everything())
            devices.store.retryBlockedEntries(devices.now())
            assertEquals(1, devices.sync().conflicts)
            assertEquals(HERE, devices.localText)
            assertEquals(THERE, devices.serverText)
        }
    }

    @Test
    fun `leaves alone words with nothing queued, and a note the server never had`() = runTest {
        devices.synced()
        devices.edit()
        devices.driver.run("DELETE FROM syncQueue")
        devices.otherDeviceWrites()
        changesNothing("queue entry lost")

        val made = TwoDevices().apply { create(HERE) }
        made.otherDeviceMakes(THERE, noteOne)
        assertEquals(listOf(false), made.live())
        assertEquals(HERE, made.localText)
    }

    @Test
    fun `leaves a waiting change alone when it goes back to the words the server had, and the push takes theirs`() = runTest {
        devices.synced()
        devices.edit("<p>changed</p>")
        devices.edit(BASE)
        devices.otherDeviceWrites()
        changesNothing()
        assertEquals(0, devices.sync().conflicts)
        assertEquals(THERE, devices.localText)
        assertEquals(THERE, devices.serverText)
    }

    // A conflict

    @Test
    fun `a note in conflict keeps its words, its mark and its date, and "Not now" stays`() = runTest {
        devices.inConflict()
        store.dismissConflict(noteOne)
        val note = devices.local
        val found = store.conflict(noteOne)!!
        devices.otherDeviceWrites("<p>later words from there</p>")
        assertEquals(listOf(true), devices.live())
        assertEquals(note, devices.local)
        val kept = store.conflict(noteOne)!!
        assertEquals(devices.row.value("content_hash"), kept.serverContentHash)
        assertEquals(found.detectedAt, kept.detectedAt)
        assertEquals(emptyList(), store.openConflicts())

        server.remove(noteOne)
        assertEquals(listOf(true), devices.live())
        assertEquals(note, devices.local)
        assertTrue(store.conflict(noteOne)!!.serverDeleted)
        assertEquals(emptyList(), store.openConflicts())
        changesNothing { devices.live(listOf(LiveEvent.NoteDeleted(noteOne))) }
        assertEquals(emptyList(), store.queueEntries())
    }

    @Test
    fun `does not take an older version that arrives late`() = runTest {
        devices.inConflict()
        devices.otherDeviceWrites("<p>older</p>")
        devices.otherDeviceWrites("<p>newest</p>")
        devices.pull()
        assertEquals(devices.row.value("content_hash"), store.conflict(noteOne)!!.serverContentHash)
        changesNothing()
    }

    @Test
    fun `an older row never replaces a newer one that a pull brought`() = runTest {
        devices.synced()
        devices.otherDeviceWrites("<p>older</p>")
        devices.otherDeviceWrites("<p>newer</p>")
        devices.pull()
        changesNothing()
        assertEquals("<p>newer</p>", devices.localText)
    }

    // Tags and links

    @Test
    fun `a tag changed here keeps its name, also when the other device deleted it`() {
        for (reads in listOf("pending", "synced")) runTest {
            val devices = TwoDevices()
            devices.otherDeviceSetsTag(tagId(1), "Work")
            devices.live()
            devices.store.renameTag(tagId(1), "Job", devices.now())
            devices.driver.run("UPDATE tags SET syncStatus = '$reads'")
            devices.otherDeviceSetsTag(tagId(1), "Labour")
            devices.server.removeTag(tagId(1))
            assertEquals(listOf(false, false), devices.live())
            assertEquals("Job", devices.store.tag(tagId(1))?.name)
        }
    }

    @Test
    fun `an older name does not come back`() = runTest {
        devices.otherDeviceSetsTag(tagId(1), "First")
        devices.otherDeviceSetsTag(tagId(1), "Second")
        devices.pull()
        changesNothing()
    }

    @Test
    fun `a link that waits here stays as it is`() = runTest {
        devices.synced()
        for (tag in 1..3) devices.otherDeviceSetsTag(tagId(tag), "Tag $tag")
        devices.otherDeviceLinks(noteOne, tagId(2))
        devices.pull()
        store.addTag(tagId(1), noteOne, devices.now())
        store.removeTag(tagId(2), noteOne, devices.now())
        server.changes.clear()
        devices.otherDeviceLinks(noteOne, tagId(3))
        assertEquals(listOf(true), devices.live())
        assertEquals(listOf(tagId(1), tagId(3)).map { it.value }, store.tagLinks(noteOne).map { it.tagId })
        assertEquals(listOf(QueueOperation.ADD_TAG, QueueOperation.REMOVE_TAG), store.queuedOperations())
    }

    @Test
    fun `a note, a tag or a link this device does not have is a stranger's, and nothing is asked`() = runTest {
        devices.synced()
        changesNothing { devices.live(listOf(LiveEvent.NoteDeleted(noteTwo), LiveEvent.TagDeleted(tagId(9)), LiveEvent.LinksChanged(noteTwo), LiveEvent.Opened)) }
        assertEquals(emptyList(), server.names)
    }

    // Rows and reads that fail

    @Test
    fun `an unsafe row is not stored, and the next pull says so`() {
        for ((column, value) in listOf(
            "title" to JsonPrimitive("Plain"), "content" to JsonPrimitive("<p>Plain</p>"), "encryption_iv" to JsonPrimitive(""),
            "encryption_version" to JsonNull, "created_at" to JsonNull, "user_id" to JsonPrimitive(stranger.value),
        )) runTest {
            val devices = TwoDevices().apply { synced() }
            val before = devices.driver.everything()
            devices.server.update(noteOne, JsonObject(devices.sealed(THERE) + (column to value)))
            assertEquals(listOf(false), devices.live(), column)
            assertEquals(before, devices.driver.everything(), column)
            assertTrue(devices.pull().refused, column)
        }
    }

    @Test
    fun `a read that fails changes nothing`() = runTest {
        devices.synced()
        devices.otherDeviceSetsTag(tagId(1), "Work")
        devices.live()
        devices.otherDeviceLinks(noteOne, tagId(1))
        server.script("tagLinksOf", Trouble.NoConnection)
        changesNothing()
    }

    @Test
    fun `a store that takes no writes, or another user, stores nothing`() = runTest {
        devices.otherDeviceMakes()
        val event = server.changes.single()
        val behind = SchemaGate(SchemaCompatibility.DatabaseBehind(0, 1))
        for ((reason, closed, from) in listOf(
            Triple(Reason.EDITING_NOT_ALLOWED, database(devices.driver, setting = TestAccountSetting(null)), server),
            Triple(Reason.DATABASE_BEHIND, database(devices.driver, gate = behind), server),
            Triple(Reason.WRONG_USER, store, FakeNoteServer(stranger)),
        )) assertEquals(reason, assertFailsWith<LocalStoreException> { SyncPuller(closed, from).take(event) }.reason)
        assertNull(store.note(noteTwo))
        devices.live()
        val ended = object : PullServer by server {
            override suspend fun tagLinks(noteId: LowercaseUuid): List<ServerNoteTagRow> = throw SessionEndedException()
        }
        assertFailsWith<SessionEndedException> { devices.live(listOf(LiveEvent.LinksChanged(noteTwo)), ended) }
    }

    // Beside a run

    @Test
    fun `a note that comes during a pull waits for it, and the pull does not delete it`() = runTest {
        devices.synced()
        val gate = CompletableDeferred<Unit>()
        val slow = object : PullServer by server {
            override suspend fun tags(changedAfter: Instant?) = gate.await().let { server.tags(changedAfter) }
        }
        val engine = drainOf(store, FakeTransport(), pullServer = slow)
        val run = async { engine.fullSync() }
        runCurrent()
        // The pull has its list of ids by now, and this note is not on it.
        devices.otherDeviceMakes()
        val live = async { engine.take(server.changes.last()) }
        val cancelled = launch { engine.take(LiveEvent.NoteDeleted(noteOne)) }
        runCurrent()
        assertNull(store.note(noteTwo))
        cancelled.cancelAndJoin()
        gate.complete(Unit)
        assertEquals(0, run.await().pull?.deletedNotes)
        assertTrue(live.await())
        assertEquals(SyncStatus.SYNCED, assertNotNull(store.note(noteTwo)).syncStatus)
        assertNotNull(store.note(noteOne))
    }

    @Test
    fun `no pull cursor moves, so a change the stream missed is still pulled`() = runTest {
        devices.synced()
        devices.pull()
        val cursors = store.notesCursor() to store.tagsCursor()
        devices.otherDeviceWrites()
        server.changes.clear()
        devices.otherDeviceMakes()
        devices.otherDeviceSetsTag(tagId(1), "Work")
        assertEquals(listOf(true, true), devices.live())
        assertEquals(cursors, store.notesCursor() to store.tagsCursor())
        devices.pull()
        assertEquals(THERE, devices.localText)
    }
}
