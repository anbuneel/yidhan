package com.yidhan.store.sync

import com.yidhan.core.store.noteOne
import com.yidhan.core.store.noteTwo
import com.yidhan.store.SyncStatus
import com.yidhan.store.everything
import com.yidhan.store.run
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.test.runTest

/**
 * The first pull on a device (`src/services/offlineNotes.hydration.test.ts`,
 * `SyncHydrationTests.swift`). Lists of more than 1,000 rows are in `PullServerTest`.
 */
class HydrationTest {
    private val devices = TwoDevices()
    private val store get() = devices.store
    private val server get() = devices.server

    private fun asked() = server.requests.filter { it.name == "notes" || it.name == "tags" }.map { it.id }.also { server.requests.clear() }

    @Test
    fun `should not say the library is whole when any read failed or a row was refused`() = runTest {
        devices.otherDeviceMakes()
        devices.otherDeviceSetsTag(tagId(1), "Work")
        for (read in listOf("notes", "noteIds", "tags", "tagIds", "tagLinks")) {
            server.script(read, Trouble.Refused(500))
            assertEquals(1, devices.pull().errors.size)
            assertFalse(store.hasWholeLibrary(), read)
        }
        devices.otherDeviceMakes(id = noteOne, columns = arrayOf("content" to "<p>Plain</p>"))
        assertTrue(devices.pull().refused)
        assertFalse(store.hasWholeLibrary())
        server.remove(noteOne)
        asked()
        devices.pull()
        // Every pull so far read from the start.
        assertEquals(listOf("null", "null"), asked())
        assertTrue(store.hasWholeLibrary())
    }

    @Test
    fun `after a refused row the notes here stay marked until a pull has ended well, and the library is read whole again`() = runTest {
        devices.otherDeviceMakes()
        devices.otherDeviceSetsTag(tagId(1), "Work")
        devices.pull()
        assertFalse(store.isRefused())
        devices.otherDeviceMakes(id = noteOne, columns = arrayOf("content" to "<p>Plain</p>"))
        assertTrue(devices.pull().refused)
        // One that is incomplete proves nothing.
        server.script("tagLinks", Trouble.Refused(500))
        server.remove(noteOne)
        asked()
        assertEquals(1, devices.pull().errors.size)
        assertTrue(store.isRefused())
        assertEquals(listOf("null", "null"), asked())
        devices.pull()
        assertEquals(false to true, store.isRefused() to store.hasWholeLibrary())
        asked()
        devices.pull()
        assertFalse("null" in asked())
    }

    @Test
    fun `does not download again once the record is current`() = runTest {
        devices.otherDeviceMakes()
        devices.otherDeviceSetsTag(tagId(1), "Work")
        devices.pull()
        asked()
        devices.pull()
        assertFalse("null" in asked())
    }

    @Test
    fun `completes with nothing on the server`() = runTest {
        assertFalse(store.hasWholeLibrary())
        assertEquals(PullResult(), devices.pull())
        assertTrue(store.hasWholeLibrary())
    }

    @Test
    fun `downloads again and gets the notes it lacked, when a newer build asks for it`() = runTest {
        devices.otherDeviceMakes(id = noteOne)
        devices.otherDeviceMakes(id = noteTwo)
        devices.pull()
        // Lost here, and its row on the server will never be new again.
        devices.driver.run("DELETE FROM notes WHERE id = '$noteOne'")
        devices.pull()
        assertNull(store.note(noteOne))
        devices.driver.run("UPDATE hydration SET cacheVersion = 0")
        assertFalse(store.hasWholeLibrary())
        assertEquals(PullResult(pulledNotes = 1), devices.pull())
        assertNotNull(store.note(noteOne))
        assertTrue(store.hasWholeLibrary())
    }

    /** The web does not hydrate while a change waits. Here it can: this is a pull like any other. */
    @Test
    fun `clears no unsent work, no conflict and no queued change`() = runTest {
        devices.inConflict()
        devices.create(HERE, noteTwo)
        devices.driver.run("DELETE FROM hydration")
        val before = devices.driver.everything().minus("pullCursors")
        assertEquals(PullResult(), devices.pull())
        assertEquals(before, devices.driver.everything().minus("pullCursors"))
        assertEquals(SyncStatus.CONFLICT, devices.local.syncStatus)
        assertTrue(store.hasWholeLibrary())
    }
}
