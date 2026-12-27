package com.yidhan.store.sync

import com.yidhan.core.library.ServerNoteTagRow
import com.yidhan.core.store.TestAccountSetting
import com.yidhan.core.store.noteOne
import com.yidhan.core.store.noteTwo
import com.yidhan.core.store.stranger
import com.yidhan.core.sync.PullServer
import com.yidhan.core.sync.SchemaCompatibility
import com.yidhan.core.sync.SchemaGate
import com.yidhan.core.sync.SessionEndedException
import com.yidhan.core.vault.VaultProcedureException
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
import com.yidhan.store.run
import com.yidhan.store.setPinned
import com.yidhan.store.sync.PullError.Read
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runTest

private val DOWN = Trouble.Refused(500, "XX000")

/** What a pull must leave alone (`SyncPullShouldNotFireTests.swift`). */
class SyncPullShouldNotFireTest {
    private val devices = TwoDevices()
    private val store get() = devices.store
    private val server get() = devices.server

    private fun everything() = devices.driver.everything().minus("pullCursors")

    /** Pulls, and nothing here may have changed but the cursors. */
    private suspend fun pullChangesNothing(message: String? = null): PullResult {
        val before = everything()
        return devices.pull().also { assertEquals(before, everything(), message) }
    }

    // What waits here

    @Test
    fun `a waiting pin or trash keeps the pull off the note, its links and its words`() {
        for (change in METADATA_CHANGES.filter { !it.startsInTrash } + TRASHED) for (status in listOf("pending", "blocked")) for (reads in SyncStatus.entries - SyncStatus.CONFLICT) runTest {
            val devices = TwoDevices().apply { synced() }
            val tag = devices.store.createTag("Kept", devices.now())
            devices.store.addTag(tag, noteOne, devices.now())
            devices.sync()
            change.make(devices.store, devices::now)
            devices.driver.run("UPDATE syncQueue SET status = '$status'")
            // As a send of words leaves it while the pin still waits.
            devices.driver.run("UPDATE notes SET syncStatus = '${reads.stored}'")
            devices.otherDeviceWrites()
            devices.otherDeviceSetsTag(tagId(2), "Other")
            devices.server.links.clear()
            devices.otherDeviceLinks(noteOne, tagId(2))
            val before = devices.driver.everything()

            assertEquals(PullResult(pulledTags = 1), devices.pull(), "$change $status $reads")

            for (table in listOf("notes", "noteTags", "syncQueue")) assertEquals(before[table], devices.driver.everything()[table], "$change $status $reads")
        }
    }

    @Test
    fun `should skip notes with pending syncStatus`() = runTest {
        devices.synced()
        devices.edit()
        devices.otherDeviceWrites()
        assertEquals(0, pullChangesNothing().pulledNotes)
        assertEquals(HERE, devices.localText)
        // The same with its queue entry lost.
        devices.driver.run("DELETE FROM syncQueue")
        assertEquals(0, pullChangesNothing().pulledNotes)
    }

    @Test
    fun `a note made here keeps its words when the server has others under its id`() = runTest {
        devices.create(HERE)
        devices.otherDeviceMakes(THERE, noteOne)
        pullChangesNothing()
        assertEquals(HERE, devices.localText)
    }

    @Test
    fun `an edit saved while the pull is on the network is kept`() = runTest {
        devices.synced()
        devices.otherDeviceWrites()
        server.before = { if (it.name == "tagLinks") devices.edit() }
        assertEquals(0, devices.pull().pulledNotes)
        assertEquals(HERE, devices.localText)
        assertEquals(SyncStatus.PENDING, devices.local.syncStatus)
        // Its own send finds the other words, and both are kept.
        server.before = {}
        assertEquals(1, devices.sync().conflicts)
        assertEquals(HERE, devices.localText)
        assertEquals(devices.row.value("content_hash"), store.conflict(noteOne)!!.serverContentHash)
    }

    @Test
    fun `a note in conflict stays as it is, and its other version becomes the newest`() = runTest {
        devices.inConflict()
        val note = devices.local
        val found = store.conflict(noteOne)!!
        devices.otherDeviceWrites("<p>a third</p>")
        assertEquals(0, devices.pull().pulledNotes)
        assertEquals(note, devices.local)
        val newest = store.conflict(noteOne)!!
        assertEquals(devices.row.value("content_hash"), newest.serverContentHash)
        assertEquals(devices.row.value("updated_at"), newest.serverUpdatedAtRaw)
        assertEquals(found.detectedAt, newest.detectedAt)
        // The row is still there.
        pullChangesNothing()
        // Nor does a delete on the server end it.
        server.remove(noteOne)
        assertEquals(0, devices.pull().deletedNotes)
        assertEquals(note, devices.local)
        assertEquals(emptyList(), store.queueEntries())
    }

    @Test
    fun `a note in conflict is not called deleted by a pull that did not read every list`() {
        for ((name, read) in listOf("noteIds" to Read.NOTE_IDS, "tagIds" to Read.TAG_IDS, "tagLinks" to Read.TAG_LINKS)) for (isGone in listOf(false, true)) runTest {
            val devices = TwoDevices().apply { inConflict() }
            devices.pull()
            if (isGone) devices.server.remove(noteOne)
            val before = devices.driver.everything()
            for (trouble in listOf(DOWN, Trouble.NoConnection)) {
                devices.server.script(name, trouble)
                assertEquals(PullResult(errors = devices.failure(read, trouble)), devices.pull(), name)
                assertEquals(before, devices.driver.everything(), name)
            }
            devices.pull()
            assertEquals(isGone, devices.store.conflict(noteOne)!!.serverDeleted, name)
        }
    }

    @Test
    fun `a note made here and never sent is no conflict, whatever the server lists`() = runTest {
        devices.create(HERE)
        pullChangesNothing()
        devices.driver.run("UPDATE syncQueue SET status = 'blocked'")
        pullChangesNothing()
        assertEquals(SyncStatus.PENDING, devices.local.syncStatus)
        assertNull(store.conflict(noteOne))
    }

    @Test
    fun `a note deleted elsewhere stays while anything of it waits here`() {
        for ((name, change) in listOf<Pair<String, TwoDevices.() -> Unit>>(
            "words" to { edit() },
            "pin" to { store.setPinned(noteOne, true, now()) },
            "pin on a note that reads synced" to {
                store.setPinned(noteOne, true, now())
                driver.run("UPDATE notes SET syncStatus = 'synced'")
            },
            "blocked trash" to {
                store.moveToTrash(noteOne, now())
                driver.run("UPDATE syncQueue SET status = 'blocked'")
            },
        )) runTest {
            val devices = TwoDevices().apply { synced() }
            devices.change()
            devices.server.remove(noteOne)
            val before = devices.driver.everything()
            assertEquals(PullResult(), devices.pull(), name)
            assertEquals(before, devices.driver.everything(), name)
        }
    }

    @Test
    fun `a note deleted here is not brought back while its delete waits`() = runTest {
        devices.synced()
        store.moveToTrash(noteOne, devices.now())
        store.deletePermanently(noteOne, devices.now())
        devices.otherDeviceWrites()
        pullChangesNothing()
        assertNull(store.note(noteOne))
    }

    @Test
    fun `an older row never replaces a newer one that came during the pull`() = runTest {
        devices.synced()
        devices.otherDeviceWrites("<p>older</p>")
        server.before = { request ->
            if (request.name == "tagLinks") {
                server.before = {}
                devices.otherDeviceWrites("<p>newer</p>")
                devices.pull()
            }
        }
        assertEquals(0, devices.pull().pulledNotes)
        assertEquals("<p>newer</p>", devices.localText)
        assertEquals(PullResult(), devices.pull())
    }

    // Unsafe rows

    @Test
    fun `one unsafe row anywhere stores nothing and deletes nothing`() {
        for ((name, columns) in listOf(
            "title" to listOf("title" to "Plain"),
            "content" to listOf("content" to "<p>Plain</p>"),
            "in the trash" to listOf("content" to "<p>Plain</p>", "deleted_at" to "2026-12-10T00:00:00+00:00"),
            "no ciphertext" to listOf("encrypted_payload" to null),
            "no iv" to listOf("encryption_iv" to ""),
            "no version" to listOf("encryption_version" to null),
            "no hash" to listOf("content_hash" to null),
            "no date" to listOf("created_at" to null),
            "another user's" to listOf("user_id" to stranger.value),
        )) runTest {
            val devices = TwoDevices().apply { synced() }
            devices.pull()
            devices.otherDeviceWrites()
            devices.otherDeviceMakes(THERE, tagId(90))
            // The newest, so it comes last.
            devices.otherDeviceMakes(THERE, noteTwo, *columns.toTypedArray())
            devices.otherDeviceSetsTag(tagId(1), "New")
            devices.driver.run("INSERT INTO tags (id, userId, name, color, createdAt, syncStatus, localUpdatedAt) SELECT '${tagId(2)}', userId, 'Gone', 'gold', 1, 'synced', 1 FROM notes")
            val before = devices.driver.everything()

            val result = devices.pull()

            assertEquals(PullResult(refused = true, errors = result.errors), result, name)
            assertEquals(Read.NOTES, result.errors.single().read)
            assertTrue("Refusing" in result.errors.single().message || name == "no date", result.errors.single().message)
            assertTrue("Plain" !in result.errors.single().message)
            assertEquals(before, devices.driver.everything(), name)
        }
    }

    // Reads that fail

    @Test
    fun `a list that fails deletes nothing on any of them`() {
        for ((name, read) in listOf("noteIds" to Read.NOTE_IDS, "tagIds" to Read.TAG_IDS, "tagLinks" to Read.TAG_LINKS)) runTest {
            val devices = TwoDevices()
            for (note in listOf(noteOne, noteTwo)) devices.otherDeviceMakes(id = note)
            for (tag in 1..2) devices.otherDeviceSetsTag(tagId(tag), "Tag $tag")
            for (note in listOf(noteOne, noteTwo)) for (tag in 1..2) devices.otherDeviceLinks(note, tagId(tag))
            assertEquals(PullResult(pulledNotes = 2, pulledTags = 2, addedLinks = 4), devices.pull())
            devices.server.remove(noteTwo)
            devices.server.tags -= tagId(2).value
            devices.server.links.clear()
            val before = devices.driver.everything()

            for (trouble in listOf(DOWN, Trouble.NoConnection)) {
                devices.server.script(name, trouble)
                assertEquals(PullResult(errors = devices.failure(read, trouble)), devices.pull(), name)
                assertEquals(before, devices.driver.everything(), name)
            }

            assertEquals(PullResult(deletedNotes = 1, deletedTags = 1, removedLinks = 1), devices.pull(), name)
        }
    }

    private fun TwoDevices.failure(read: Read, trouble: Trouble) =
        listOf(PullError(read, if (trouble === DOWN) "[XX000] fake refusal" else "No answer from the server", noAnswer = trouble !== DOWN))

    @Test
    fun `should return errors when notes pull fails but still process tags`() = runTest {
        devices.otherDeviceMakes(id = noteOne)
        devices.otherDeviceSetsTag(tagId(1), "Work", "terracotta")
        devices.otherDeviceLinks(noteOne, tagId(1))
        server.script("notes", DOWN)
        // The link's note is not here, so the link waits for it.
        assertEquals(PullResult(pulledTags = 1, errors = listOf(PullError(Read.NOTES, "[XX000] fake refusal"))), devices.pull())
        assertEquals("Work", store.tag(tagId(1))?.name)
        assertNull(store.notesCursor())
        server.script("tags", DOWN)
        devices.otherDeviceSetsTag(tagId(1), "Job")
        assertEquals(PullResult(pulledNotes = 1, addedLinks = 1, errors = listOf(PullError(Read.TAGS, "[XX000] fake refusal"))), devices.pull())
        assertEquals(PullResult(pulledTags = 1), devices.pull())
    }

    // Links

    @Test
    fun `a link stays while a change to it waits, or was never sent`() = runTest {
        devices.synced()
        for (tag in 1..4) devices.otherDeviceSetsTag(tagId(tag), "Tag $tag")
        for (tag in listOf(2, 3)) devices.otherDeviceLinks(noteOne, tagId(tag))
        devices.pull()
        // Added here, removed here, and removed here with the change blocked.
        store.addTag(tagId(1), noteOne, devices.now())
        store.removeTag(tagId(2), noteOne, devices.now())
        store.removeTag(tagId(3), noteOne, devices.now())
        devices.driver.run("UPDATE syncQueue SET status = 'blocked' WHERE entityId LIKE '%${tagId(3)}'")
        devices.driver.run("INSERT INTO noteTags (noteId, tagId, syncStatus) VALUES ('$noteOne', '${tagId(4)}', 'pending')")
        pullChangesNothing()
        assertEquals(listOf(tagId(1), tagId(4)).map { it.value }, store.tagLinks(noteOne).map { it.tagId })
    }

    @Test
    fun `links survive a note deleted elsewhere under unsent words, and come back with it`() = runTest {
        devices.synced()
        devices.otherDeviceSetsTag(tagId(1), "Work")
        devices.otherDeviceLinks(noteOne, tagId(1))
        devices.pull()
        devices.edit()
        server.remove(noteOne)
        pullChangesNothing()
        devices.sync()
        devices.sync()
        assertEquals(HERE, devices.serverText)
        assertEquals(setOf("$noteOne:${tagId(1)}"), server.links)
    }

    // Tags

    @Test
    fun `a tag changed here keeps its name, and one made here stays`() = runTest {
        devices.otherDeviceSetsTag(tagId(1), "Work")
        devices.pull()
        store.renameTag(tagId(1), "Job", devices.now())
        val made = store.createTag("Made here", devices.now())
        devices.otherDeviceSetsTag(tagId(1), "Labour")
        pullChangesNothing()
        // One that reads synced while its rename waits, and one deleted on the server.
        devices.driver.run("UPDATE tags SET syncStatus = 'synced'")
        server.tags.clear()
        pullChangesNothing()
        assertEquals(setOf("Job", "Made here"), store.tags().map { it.name }.toSet())
        assertNotNull(store.tag(made))
    }

    // Who, and when

    @Test
    fun `a store that takes no writes, or another user, asks for nothing`() = runTest {
        devices.otherDeviceMakes()
        val behind = SchemaGate(SchemaCompatibility.DatabaseBehind(0, 1))
        for ((reason, closed, from) in listOf(
            Triple(Reason.EDITING_NOT_ALLOWED, database(devices.driver, setting = TestAccountSetting(null)), server),
            Triple(Reason.DATABASE_BEHIND, database(devices.driver, gate = behind), server),
            Triple(Reason.WRONG_USER, store, FakeNoteServer(stranger)),
        )) {
            assertEquals(reason, assertFailsWith<LocalStoreException> { SyncPuller(closed, from).pull() }.reason)
            assertEquals(emptyList(), from.requests)
        }
        assertNull(store.note(noteTwo))
    }

    @Test
    fun `a pull that ends early has changed nothing`() = runTest {
        devices.synced()
        devices.otherDeviceWrites()
        val gate = SchemaGate()
        val gated = database(devices.driver, gate = gate)
        fun last(end: suspend () -> Unit) = object : PullServer by server {
            override suspend fun tagLinks(): List<ServerNoteTagRow> = end().let { emptyList() }
        }
        val before = devices.driver.everything()
        assertFailsWith<SessionEndedException> { devices.pull(last { throw SessionEndedException() }) }
        val changed = last { throw VaultProcedureException(VaultProcedureException.Reason.ACCOUNT_CHANGED) }
        assertEquals(Reason.WRONG_USER, assertFailsWith<LocalStoreException> { devices.pull(changed) }.reason)
        val closing = last { gate.compatibility = SchemaCompatibility.DatabaseBehind(0, 1) }
        assertEquals(Reason.DATABASE_BEHIND, assertFailsWith<LocalStoreException> { SyncPuller(gated, closing).pull() }.reason)
        // Cancelled as the last answer comes.
        lateinit var pull: Job
        pull = launch { devices.pull(last { pull.cancel() }) }
        pull.join()
        assertTrue(pull.isCancelled)
        assertEquals(before, devices.driver.everything())
    }

    @Test
    fun `should not create sync queue entries`() = runTest {
        devices.otherDeviceMakes()
        devices.otherDeviceSetsTag(tagId(1), "Work")
        devices.otherDeviceLinks(noteTwo, tagId(1))
        assertEquals(PullResult(pulledNotes = 1, pulledTags = 1, addedLinks = 1), devices.pull())
        assertEquals(emptyList<QueueOperation>(), store.queuedOperations())
        server.requests.clear()
        devices.sync()
        assertEquals(emptyList(), server.names)
    }
}
