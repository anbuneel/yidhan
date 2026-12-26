package com.yidhan.store.sync

import com.yidhan.core.store.noteOne
import com.yidhan.core.store.noteTwo
import com.yidhan.store.QueueOperation
import com.yidhan.store.QueueStatus
import com.yidhan.store.SyncStatus
import com.yidhan.store.addTag
import com.yidhan.store.createTag
import com.yidhan.store.deletePermanently
import com.yidhan.store.deleteTag
import com.yidhan.store.moveToTrash
import com.yidhan.store.removeTag
import com.yidhan.store.restoreFromTrash
import com.yidhan.store.run
import com.yidhan.store.setPinned
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.test.runTest

/**
 * The twins of `syncEngine.network.test.ts`, by the web's names: what a failed request does to a
 * queued change. How an answer over HTTP becomes a failure is in `NoteWriteServerTest` (`supabase`).
 *
 * The others are where their subject is: `recognises a note that is already there` and the three
 * checks that fail in `NoteWritesTest` and `TagWritesTest`, `never blocks a change however often the
 * connection drops` in `SyncDrainTest`, and `Retry drops a blocked change this device has undone, and
 * no other` in `SyncQueueTest`.
 */
class SyncNetworkTest {
    private val devices = TwoDevices()
    private val store get() = devices.store
    private val server get() = devices.server
    private val refused = Trouble.Refused(403, "42501", "new row violates row-level security policy")

    private fun test(body: suspend TwoDevices.() -> Unit) = runTest {
        devices.synced()
        devices.body()
    }

    private fun queue() = store.queueEntries()

    private fun TwoDevices.pin(pinned: Boolean = true) = store.setPinned(noteOne, pinned, now())

    @Test
    fun `stays pending after a passing failure, and the next sync sends it`() {
        for (trouble in listOf(Trouble.NoConnection, Trouble.Refused(503), Trouble.Refused(502), Trouble.Refused(429))) with(TwoDevices()) {
            runTest {
                synced()
                pin()
                server.script("updateNote", trouble)
                sync().let { assertEquals(Triple(0, 1, 0), Triple(it.processed, it.failed, it.blocked)) }
                assertEquals(QueueStatus.PENDING, store.queueEntries().single().status)
                sync().let { assertEquals(1 to 0, it.processed to it.blocked) }
                assertEquals("true", row.value("pinned"))
                assertEquals(emptyList(), store.queueEntries())
            }
        }
    }

    @Test
    fun `still blocks after five answers of 503`() = test {
        pin()
        server.script("updateNote", *Array(5) { Trouble.Refused(503, message = "unavailable") })
        repeat(4) { sync() }
        assertEquals(QueueStatus.PENDING to 4L, queue().single().let { it.status to it.retryCount })
        assertEquals(1, sync().blocked)
        assertEquals(QueueStatus.BLOCKED to "unavailable", queue().single().let { it.status to it.lastError })
    }

    @Test
    fun `blocks at once and keeps the code and message`() = test {
        pin()
        server.script("updateNote", refused)
        sync().let { assertEquals(1 to 0, it.blocked to it.failed) }
        assertEquals("[42501] new row violates row-level security policy", queue().single().lastError)
    }

    // Retry after a later change replaced the blocked one

    /** Blocks the queued change, makes a newer one, syncs it, then presses Retry. */
    private suspend fun TwoDevices.blockThen(request: String, later: () -> Unit) {
        server.script(request, refused)
        sync()
        assertEquals(QueueStatus.BLOCKED, queue().single().status)
        later()
        sync()
        store.retryBlockedEntries(now())
        sync()
        assertEquals(emptyList(), queue())
    }

    @Test
    fun `leaves a restored note restored`() = test {
        store.moveToTrash(noteOne, now())
        blockThen("updateNote") { store.restoreFromTrash(noteOne, now()) }
        assertNull(row.value("deleted_at"))
    }

    @Test
    fun `keeps the last pin choice`() = test {
        pin()
        blockThen("updateNote") { pin(false) }
        assertEquals("false", row.value("pinned"))
    }

    @Test
    fun `leaves a removed tag removed, and a re-added one in place`() = test {
        val tag = store.createTag("Work", now())
        sync()
        store.addTag(tag, noteOne, now())
        blockThen("addTagLink") { store.removeTag(tag, noteOne, now()) }
        assertEquals(emptySet(), server.links)

        store.addTag(tag, noteOne, now())
        sync()
        store.removeTag(tag, noteOne, now())
        blockThen("removeTagLink") { store.addTag(tag, noteOne, now()) }
        assertEquals(setOf("$noteOne:$tag"), server.links)
    }

    @Test
    fun `Retry on a blocked change nothing replaced sends it`() = test {
        store.moveToTrash(noteOne, now())
        server.script("updateNote", refused)
        sync()
        // A different kind of change does not replace the fade.
        store.pin()
        assertEquals(1, store.retryBlockedEntries(now()))
        sync()
        assertEquals("true", row.value("pinned"))
        assertNotNull(row.value("deleted_at"))
    }

    // Changes blocked by an earlier version of the app

    private fun TwoDevices.blockAll() = driver.run("UPDATE syncQueue SET status = 'blocked', blockedAt = 1")

    @Test
    fun `Retry drops a fade the note no longer shows, and sends the rest`() = test {
        store.fade()
        pin()
        blockAll()
        store.retryBlockedEntries(now())
        sync()
        assertEquals("true" to null, row.value("pinned") to row.value("deleted_at"))
        assertEquals(emptyList(), queue())
    }

    @Test
    fun `Retry clears a tag change whose note is gone, and never a blocked create`() = test {
        store.addTag(noteTwo)
        create(id = noteTwo)
        blockAll()
        driver.run("DELETE FROM notes WHERE id = '$noteTwo'")
        store.retryBlockedEntries(now())
        assertEquals(listOf(QueueOperation.CREATE to QueueStatus.PENDING), queue().map { it.operation to it.status })
    }

    // Deleting something just tagged

    private fun TwoDevices.tagged() = listOf("One", "Other").map { store.createTag(it, now()) }.also { (one, other) ->
        create(id = noteTwo)
        driver.run("DELETE FROM syncQueue")
        store.addTag(one, noteOne, now())
        store.addTag(other, noteOne, now())
        store.addTag(one, noteTwo, now())
    }

    @Test
    fun `drops the tag changes of a permanently deleted note, and no others`() = test {
        val (one) = tagged()
        store.moveToTrash(noteOne, now())
        store.deletePermanently(noteOne, now())
        assertEquals(setOf("add_tag $noteTwo:$one", "delete $noteOne"), queue().map { it.key }.toSet())
    }

    @Test
    fun `drops the note links of a deleted tag, and no others`() = test {
        val (one, other) = tagged()
        store.deleteTag(one, now())
        assertEquals(setOf("add_tag $noteOne:$other", "delete $one"), queue().map { it.key }.toSet())
    }

    @Test
    fun `a full sync resends a change by itself once the connection is back`() = test {
        pin()
        server.script("updateNote", Trouble.NoConnection)
        fullSync()
        fullSync()
        assertEquals("true", row.value("pinned"))
    }

    // A tag added here, then removed on another device

    private fun linked() = store.tagLinks(noteOne).map { it.tagId }

    private suspend fun TwoDevices.newTag() = store.createTag("Work", now()).also {
        sync()
        store.addTag(it, noteOne, now())
    }

    @Test
    fun `goes away here too, also when the server already had the link`() {
        for (hadIt in listOf(false, true)) with(TwoDevices()) {
            runTest {
                synced()
                val tag = newTag()
                if (hadIt) otherDeviceLinks(noteOne, tag)
                assertEquals(1, sync().processed)
                pull()
                assertEquals(listOf(tag.value), store.tagLinks(noteOne).map { it.tagId })
                server.links.clear()
                now()
                pull()
                assertEquals(emptyList(), store.tagLinks(noteOne), "$hadIt")
            }
        }
    }

    @Test
    fun `stays while the add has not been sent`() = test {
        val tag = newTag()
        server.script("addTagLink", Trouble.NoConnection)
        sync()
        pull()
        assertEquals(listOf(tag.value), linked())
    }

    @Test
    fun `keeps a tag taken off and put back while the first add was being sent`() = test {
        val tag = newTag()
        server.before = {
            if (it.name == "addTagLink") {
                server.before = {}
                store.removeTag(tag, noteOne, now())
                store.addTag(tag, noteOne, now())
            }
        }
        sync()
        assertEquals(listOf(SyncStatus.PENDING), store.tagLinks(noteOne).map { it.syncStatus })
        assertEquals(listOf(QueueOperation.ADD_TAG), queue().map { it.operation })
    }

    // The question before a sign-out

    @Test
    fun `what is unsent is counted by note, blocked and in conflict too, and nothing once it is sent`() = test {
        fun counted() = store.unsent().let { it.notes to it.hasTagChanges }
        assertEquals(emptySet<Any>() to false, counted())
        val tag = store.createTag("Work", now())
        assertEquals(emptySet<Any>() to true, counted())
        store.addTag(tag, noteOne, now())
        edit()
        create(id = noteTwo)
        assertEquals(setOf(noteOne, noteTwo) to true, counted())
        blockAll()
        assertEquals(setOf(noteOne, noteTwo) to true, counted())
        store.retryBlockedEntries(now())
        fullSync()
        assertEquals(emptySet<Any>() to false, counted())

        edit("<p>again</p>")
        otherDeviceWrites()
        assertEquals(1, sync().conflicts)
        assertTrue(queue().isEmpty())
        assertEquals(setOf(noteOne) to false, counted())
    }
}
