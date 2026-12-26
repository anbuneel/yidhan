package com.yidhan.store.sync

import com.yidhan.core.store.noteOne
import com.yidhan.core.store.noteTwo
import com.yidhan.core.sync.LiveEvent
import com.yidhan.store.QueueOperation
import com.yidhan.store.SyncStatus
import com.yidhan.store.everything
import com.yidhan.store.moveToTrash
import com.yidhan.store.restoreFromTrash
import com.yidhan.store.run
import com.yidhan.store.setPinned
import java.time.Instant
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/** What a change that comes live does (`realtimeConflicts.test.ts`, `offlineNotes.test.ts`, `SyncRealtimeTests.swift`). */
class LiveChangesTest {
    private val devices = TwoDevices()
    private val store get() = devices.store
    private val server get() = devices.server

    @Test
    fun `still applies when this device has nothing unsent`() = runTest {
        devices.synced()
        devices.otherDeviceWrites()
        assertEquals(listOf(true), devices.live())
        assertEquals(THERE, devices.localText)
        assertEquals(SyncStatus.SYNCED, devices.local.syncStatus)
        assertEquals(emptyList(), store.queueEntries())
        // The same row again, and a pull of it, have nothing left to do.
        assertEquals(PullResult(), devices.pull())
        devices.edit()
        assertEquals(0, devices.sync().conflicts)
        assertEquals(HERE, devices.serverText)
    }

    @Test
    fun `should insert a new note from the server, its tag and their link`() = runTest {
        devices.otherDeviceMakes()
        devices.otherDeviceSetsTag(tagId(1), "Work")
        devices.otherDeviceLinks(noteTwo, tagId(1))
        assertEquals(listOf(true, true, true), devices.live())
        assertEquals(SyncStatus.SYNCED, store.note(noteTwo)!!.syncStatus)
        assertEquals("Work", store.tag(tagId(1))?.name)
        assertEquals(listOf(tagId(1).value), store.tagLinks(noteTwo).map { it.tagId })
        val before = devices.driver.everything().minus("pullCursors")
        assertEquals(PullResult(), devices.pull())
        assertEquals(before, devices.driver.everything().minus("pullCursors"))
        server.removeTag(tagId(1))
        assertEquals(listOf(true, false), devices.live())
        assertEquals(emptyList(), store.tagLinks(noteTwo))
        assertNull(store.tag(tagId(1)))
    }

    @Test
    fun `a link taken off elsewhere goes here, and the ones of other notes stay`() = runTest {
        for (note in listOf(noteOne, noteTwo)) devices.otherDeviceMakes(id = note)
        for (tag in 1..2) devices.otherDeviceSetsTag(tagId(tag), "Tag $tag")
        for (note in listOf(noteOne, noteTwo)) for (tag in 1..2) devices.otherDeviceLinks(note, tagId(tag))
        devices.live()
        server.removeTagLink(noteOne, tagId(1))
        assertEquals(listOf(true), devices.live())
        assertEquals(listOf(tagId(2).value), store.tagLinks(noteOne).map { it.tagId })
        assertEquals(2, store.tagLinks(noteTwo).size)
    }

    @Test
    fun `still applies over a waiting pin, whose words are all on the server`() {
        for (change in METADATA_CHANGES + TRASHED) runTest {
            val devices = TwoDevices().apply { synced() }
            if (change.startsInTrash) {
                devices.store.moveToTrash(noteOne, devices.now())
                devices.sync()
                devices.live()
            }
            change.make(devices.store, devices::now)
            val here = devices.local
            devices.otherDeviceWrites()
            assertEquals(listOf(true), devices.live(), "$change")
            assertEquals(THERE, devices.localText, "$change")
            // What waits here is newer than the row's.
            assertEquals(here.pinned to here.deletedAt, devices.local.pinned to devices.local.deletedAt, "$change")
            assertEquals(SyncStatus.PENDING, devices.local.syncStatus, "$change")

            assertEquals(DrainResult(processed = 1), devices.sync(), "$change")
            assertEquals(devices.local.pinned.toString(), devices.row.value("pinned"), "$change")
            assertEquals(devices.local.deletedAt == null, devices.row.value("deleted_at") == null, "$change")
            assertEquals(THERE, devices.serverText, "$change")
            assertEquals(SyncStatus.SYNCED, devices.local.syncStatus, "$change")
        }
    }

    @Test
    fun `a pin or a fade from the other device comes, and one that waits here stays`() = runTest {
        devices.synced()
        store.setPinned(noteOne, true, devices.now())
        devices.otherDeviceTrashes()
        assertEquals(listOf(true), devices.live())
        assertTrue(devices.local.pinned)
        assertNotNull(devices.local.deletedAt)
        assertEquals(emptyList(), store.openConflicts())
        devices.sync()
        assertEquals("true", devices.row.value("pinned"))
        assertNotNull(devices.row.value("deleted_at"))
    }

    @Test
    fun `heals a note left pending with nothing to send`() = runTest {
        devices.synced()
        devices.driver.run("UPDATE notes SET syncStatus = 'pending'")
        devices.otherDeviceWrites()
        assertEquals(listOf(true), devices.live())
        assertEquals(THERE, devices.localText)
        assertEquals(SyncStatus.SYNCED, devices.local.syncStatus)
    }

    /** Postgres does not send a large column that an update left alone. */
    @Test
    fun `a row without its ciphertext is read from the server`() = runTest {
        devices.synced()
        devices.otherDeviceWrites()
        devices.otherDeviceSets("pinned", JsonPrimitive(true))
        val bare = (server.changes.last() as LiveEvent.NoteChanged).row.let { LiveEvent.NoteChanged(it.copy(fields = it.fields.copy(encryptedPayload = null))) }
        assertEquals(listOf(true), devices.live(listOf(bare)))
        assertEquals(THERE, devices.localText)
        assertTrue(devices.local.pinned)
        assertEquals(listOf("note"), server.names)
        // Known by now, so it is not asked for again.
        assertEquals(listOf(false), devices.live(listOf(bare)))
        assertEquals(listOf("note"), server.names)
        // One more change, and the note is gone before it can be read.
        devices.otherDeviceSets("pinned", JsonPrimitive(false))
        val late = (server.changes.last() as LiveEvent.NoteChanged).row.let { LiveEvent.NoteChanged(it.copy(fields = it.fields.copy(encryptedPayload = null))) }
        server.remove(noteOne)
        assertEquals(listOf(false), devices.live(listOf(late)))
        assertNotNull(store.note(noteOne))
    }

    // Deletes and fades over unsent work

    @Test
    fun `should remove the note and its links when local state is clean`() = runTest {
        devices.synced()
        devices.otherDeviceSetsTag(tagId(1), "Work")
        devices.otherDeviceLinks(noteOne, tagId(1))
        devices.live()
        server.remove(noteOne)
        assertEquals(listOf(true, false), devices.live())
        assertNull(store.note(noteOne))
        assertEquals(emptyList(), store.tagLinks(noteOne))
        assertEquals(emptyList(), store.queueEntries())
    }

    @Test
    fun `should preserve notes with unsynced work and mark them as conflicts`() {
        for ((name, change) in listOf<Pair<String, suspend TwoDevices.() -> Unit>>(
            "words" to { edit() },
            "a pin" to { store.setPinned(noteOne, true, now()) },
            "a blocked trash of a note that reads synced" to {
                store.moveToTrash(noteOne, now())
                driver.run("UPDATE syncQueue SET status = 'blocked'")
                driver.run("UPDATE notes SET syncStatus = 'synced'")
            },
            "words and no queue entry" to {
                edit()
                driver.run("DELETE FROM syncQueue")
            },
        )) runTest {
            val devices = TwoDevices().apply { synced() }
            devices.change()
            val here = devices.localText
            devices.server.remove(noteOne)
            assertEquals(listOf(true), devices.live(), name)
            assertEquals(SyncStatus.CONFLICT, devices.local.syncStatus, name)
            assertTrue(devices.store.conflict(noteOne)!!.serverDeleted, name)
            assertEquals(listOf(noteOne), devices.store.openConflicts(), name)
            assertEquals(here, devices.localText, name)
            // Nothing that waits brings the note back.
            devices.store.retryBlockedEntries(devices.now())
            devices.sync()
            assertEquals(emptyMap(), devices.server.notes, name)
            assertEquals(SyncStatus.CONFLICT, devices.local.syncStatus, name)
        }
    }

    @Test
    fun `a fade from another device is a conflict over unsent words`() = runTest {
        devices.synced()
        devices.edit()
        devices.otherDeviceTrashes()
        assertEquals(listOf(true), devices.live())
        assertEquals(listOf(noteOne), store.openConflicts())
        assertNull(devices.local.deletedAt)
        assertTrue(devices.preview().isFadedElsewhere)
        assertEquals(1, devices.sync().conflicts)
        assertEquals(HERE, devices.localText)
    }

    @Test
    fun `a fade is not a conflict when this device has faded or restored the note itself`() {
        for (trashes in listOf(true, false)) runTest {
            val devices = TwoDevices().apply { synced() }
            devices.edit()
            devices.store.moveToTrash(noteOne, devices.now())
            if (!trashes) devices.store.restoreFromTrash(noteOne, devices.now())
            devices.otherDeviceTrashes()
            assertEquals(listOf(false), devices.live())
            assertEquals(emptyList(), devices.store.openConflicts())
        }
    }

    @Test
    fun `the server's columns are stored as they are`() = runTest {
        devices.otherDeviceMakes(THERE, noteOne, "deleted_at" to "2026-12-10T00:00:00.5+00:00", "display_updated_at" to "2026-12-09T00:00:00+00:00")
        val row = devices.row
        devices.live()
        assertEquals(Instant.parse("2026-12-10T00:00:00.500Z").toEpochMilli(), devices.local.deletedAt)
        assertEquals(Instant.parse("2026-12-09T00:00:00Z").toEpochMilli(), devices.local.updatedAt)
        assertEquals(row.value("updated_at"), devices.local.serverUpdatedAtRaw)
        server.update(noteOne, JsonObject(mapOf("deleted_at" to JsonNull)))
        devices.live()
        assertNull(devices.local.deletedAt)
        assertEquals(emptyList<QueueOperation>(), store.queuedOperations())
    }
}
