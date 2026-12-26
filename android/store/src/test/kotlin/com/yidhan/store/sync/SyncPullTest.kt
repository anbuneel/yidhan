package com.yidhan.store.sync

import com.yidhan.core.crypto.uuid
import com.yidhan.core.library.LibraryTime
import com.yidhan.core.store.noteOne
import com.yidhan.core.store.noteTwo
import com.yidhan.core.store.opened
import com.yidhan.store.SyncStatus
import com.yidhan.store.addTag
import com.yidhan.store.createTag
import com.yidhan.store.fields
import com.yidhan.store.run
import com.yidhan.store.setPinned
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

private fun ms(text: String?) = LibraryTime.parse(text)!!.toEpochMilli()

/** `src/services/syncEngine.pull.test.ts` and `SyncPullTests.swift`. What a pull must not do is in [SyncPullShouldNotFireTest]. */
class SyncPullTest {
    private val devices = TwoDevices()
    private val store get() = devices.store
    private val server get() = devices.server

    /** What the last pull asked for notes after. */
    private val askedAfter get() = server.requests.last { it.name == "notes" }.id

    // Notes

    @Test
    fun `should apply pulled notes`() = runTest {
        val row = devices.otherDeviceMakes(THERE, noteOne, "deleted_at" to "2026-12-10T00:00:00.5+00:00")
        server.update(noteOne, JsonObject(mapOf("pinned" to JsonPrimitive(true))))
        assertEquals(PullResult(pulledNotes = 1), devices.pull())
        val local = devices.local
        val hash = row.value("content_hash")
        assertEquals(SyncStatus.SYNCED, local.syncStatus)
        assertEquals(listOf(hash, hash), listOf(local.contentHash, local.confirmedContentHash))
        assertEquals(devices.row.value("updated_at"), local.serverUpdatedAtRaw)
        assertEquals(List(3) { ms(devices.row.value("updated_at")) }, listOf(local.serverUpdatedAt, local.lastSyncedAt, local.localUpdatedAt))
        assertEquals(ms("2026-12-10T00:00:00.5Z"), local.deletedAt)
        assertTrue(local.pinned)
        assertEquals(THERE, devices.localText)
        assertEquals(THERE, local.fields.opened().content)
    }

    @Test
    fun `a synced note takes the words and the metadata of another device, and an edit then goes through`() = runTest {
        devices.synced()
        devices.otherDeviceWrites()
        devices.otherDeviceSets("pinned", JsonPrimitive(true))
        assertEquals(1, devices.pull().pulledNotes)
        assertEquals(THERE, devices.localText)
        assertTrue(devices.local.pinned)
        devices.edit()
        assertEquals(DrainResult(processed = 1), devices.sync())
        assertEquals(HERE, devices.serverText)
    }

    @Test
    fun `words sent before the pull are not taken for known after it`() = runTest {
        devices.synced()
        val first = devices.row.filterKeys { it.startsWith("encr") || it == "content_hash" }
        devices.otherDeviceWrites()
        devices.pull()
        devices.edit()
        // The other device goes back to the words this one sent first.
        server.update(noteOne, JsonObject(first))
        assertEquals(1, devices.sync().conflicts)
    }

    @Test
    fun `should keep display chronology separate from the sync cursor when pulling notes`() = runTest {
        devices.synced()
        devices.pull()
        val cursor = store.notesCursor()!!
        // An import: old dates, and new on the server.
        val row = devices.otherDeviceMakes(THERE, noteTwo, "created_at" to "2024-01-10T00:00:00+00:00", "display_updated_at" to "2024-01-12T00:00:00+00:00")
        assertEquals(1, devices.pull().pulledNotes)
        assertEquals(isoTime(cursor), askedAfter)
        val stored = store.note(noteTwo)!!
        assertEquals(ms("2024-01-10T00:00:00Z"), stored.createdAt)
        assertEquals(ms("2024-01-12T00:00:00Z"), stored.updatedAt)
        assertEquals(ms(row.value("updated_at")), stored.serverUpdatedAt)
        assertEquals(ms(row.value("updated_at")), store.notesCursor())
    }

    @Test
    fun `should delete synced-only notes missing from server membership`() = runTest {
        devices.synced()
        devices.otherDeviceMakes()
        val tag = store.createTag("Queued", devices.now())
        devices.sync()
        devices.pull()
        // Its link write can only fail now.
        store.addTag(tag, noteOne, devices.now())
        server.remove(noteOne)
        assertEquals(1, devices.pull().deletedNotes)
        assertNull(store.note(noteOne))
        assertNotNull(store.note(noteTwo))
        assertEquals(emptyList(), store.queueEntries())
        assertEquals(emptyList(), store.tagLinks(noteOne))
    }

    @Test
    fun `a note in a format this build does not know is kept as it is`() = runTest {
        val row = devices.otherDeviceMakes(THERE, noteOne)
        server.notes[noteOne.value] = JsonObject(row + ("encryption_version" to JsonPrimitive(99)))
        assertEquals(1, devices.pull().pulledNotes)
        assertEquals(99, devices.local.encryptionVersion)
        assertEquals(row.value("encrypted_payload"), devices.local.encryptedPayload)
    }

    @Test
    fun `a library past 1000 notes comes whole, and then only what changed`() = runTest {
        val ids = (1..1500).map { uuid("b0000000-0000-4000-8000-%012d".format(it)) }
        // The same words for all: only the count matters.
        val words = devices.sealed(THERE)
        for (id in ids) {
            val time = JsonPrimitive(server.now())
            server.notes[id.value] = JsonObject(
                words + mapOf("id" to JsonPrimitive(id.value), "created_at" to time, "display_updated_at" to time, "updated_at" to time),
            )
        }
        for (tag in 1..1100) devices.otherDeviceSetsTag(tagId(tag), "Tag $tag")
        for ((index, id) in ids.withIndex()) devices.otherDeviceLinks(id, tagId(index % 1100 + 1))
        assertEquals(PullResult(pulledNotes = 1500, pulledTags = 1100, addedLinks = 1500), devices.pull())
        assertEquals(PullResult(), devices.pull())
        devices.otherDeviceSets("pinned", JsonPrimitive(true), ids[3])
        for (id in ids.takeLast(200)) server.remove(id)
        server.links.removeAll { it.startsWith(ids[700].value) }
        assertEquals(PullResult(pulledNotes = 1, deletedNotes = 200, removedLinks = 1), devices.pull())
    }

    // Cursors

    @Test
    fun `the first pull asks for everything, and so does one while a synced note is unconfirmed`() = runTest {
        devices.synced()
        devices.pull()
        assertEquals("null", askedAfter)
        devices.pull()
        assertEquals(isoTime(devices.local.serverUpdatedAt!!), askedAfter)
        devices.driver.run("UPDATE notes SET confirmedContentHash = NULL")
        assertEquals(1, devices.pull().pulledNotes)
        assertEquals("null", askedAfter)
        assertEquals(devices.local.contentHash, devices.local.confirmedContentHash)
        devices.pull()
        assertNotEquals("null", askedAfter)
    }

    @Test
    fun `a send does not move the cursor past another device's change`() = runTest {
        devices.synced()
        devices.pull()
        devices.otherDeviceMakes()
        devices.edit()
        devices.sync()
        assertTrue(devices.row.value("updated_at")!! > server.notes.getValue(noteTwo.value).value("updated_at")!!)
        devices.pull()
        assertNotNull(store.note(noteTwo))
        // Its own note took the date the server gave it, and that is the end of it.
        assertEquals(ms(devices.row.value("display_updated_at")), devices.local.updatedAt)
        assertEquals(PullResult(), devices.pull())
    }

    /** The create landed, its answer was lost, and another device pinned the note: settling it takes the version and not the pin. */
    @Test
    fun `a note left alone is read again until it is taken`() = runTest {
        devices.create()
        server.script("insertNote", Trouble.LostAnswer)
        devices.sync()
        devices.otherDeviceSets("pinned", JsonPrimitive(true))
        devices.otherDeviceMakes()
        assertEquals(1, devices.pull().pulledNotes)
        assertEquals(DrainResult(processed = 1), devices.sync())
        assertEquals(false, devices.local.pinned)
        assertEquals(1, devices.pull().pulledNotes)
        assertTrue(devices.local.pinned)
        assertEquals(PullResult(), devices.pull())
    }

    @Test
    fun `a tag left alone is read again until it is taken`() = runTest {
        val tag = store.createTag("Here", devices.now())
        devices.otherDeviceSetsTag(tag, "There")
        devices.otherDeviceSetsTag(tagId(1), "Later")
        assertEquals(1, devices.pull().pulledTags)
        devices.sync()
        assertEquals("Here", store.tag(tag)!!.name)
        assertEquals(1, devices.pull().pulledTags)
        assertEquals("There", store.tag(tag)!!.name)
    }

    /** A blocked pin the reader has undone leaves the queue, and the row stays "pending". */
    @Test
    fun `a pending note with nothing left to send takes the server's`() = runTest {
        devices.synced()
        store.setPinned(noteOne, true, devices.now())
        devices.driver.run("DELETE FROM syncQueue")
        devices.otherDeviceWrites()
        assertEquals(1, devices.pull().pulledNotes)
        assertEquals(SyncStatus.SYNCED, devices.local.syncStatus)
        assertEquals(THERE, devices.localText)
    }

    // Tags and links

    @Test
    fun `tags come with their names, and an unknown colour as the default`() = runTest {
        devices.otherDeviceSetsTag(tagId(1), "Work", "terracotta")
        devices.otherDeviceSetsTag(tagId(2), "Odd", "neon")
        devices.otherDeviceSetsTag(tagId(3), "None", null)
        assertEquals(3, devices.pull().pulledTags)
        assertEquals(listOf("terracotta", "stone", "stone"), store.tags().map { it.color })
        assertTrue(store.tags().all { it.syncStatus == SyncStatus.SYNCED })
        devices.otherDeviceSetsTag(tagId(1), "Job", "terracotta")
        // Touched and not changed.
        devices.otherDeviceSetsTag(tagId(3), "None", null)
        assertEquals(1, devices.pull().pulledTags)
        assertEquals("Job", store.tag(tagId(1))!!.name)
    }

    @Test
    fun `a tag deleted elsewhere goes with its links and what is queued for them`() = runTest {
        devices.synced()
        for (tag in 1..2) devices.otherDeviceSetsTag(tagId(tag), "Tag $tag")
        devices.pull()
        for (tag in 1..2) store.addTag(tagId(tag), noteOne, devices.now())
        server.tags -= tagId(1).value
        assertEquals(1, devices.pull().deletedTags)
        assertEquals(listOf("$noteOne:${tagId(2)}"), store.queueEntries().map { it.entityId })
        assertEquals(listOf(tagId(2).value), store.tagLinks(noteOne).map { it.tagId })
    }

    @Test
    fun `links are read on every pull, also when nothing else has changed`() = runTest {
        devices.synced()
        devices.otherDeviceSetsTag(tagId(1), "Work")
        devices.pull()
        devices.otherDeviceLinks(noteOne, tagId(1))
        assertEquals(PullResult(addedLinks = 1), devices.pull())
        val link = store.tagLinks(noteOne).single()
        // One it holds already is not written again.
        assertEquals(PullResult(), devices.pull())
        assertEquals(link, store.tagLinks(noteOne).single())
        server.links.clear()
        assertEquals(PullResult(removedLinks = 1), devices.pull())
        assertEquals(emptyList(), store.tagLinks(noteOne))
    }

    @Test
    fun `a pending link with nothing queued that the server has is synced`() = runTest {
        devices.synced()
        devices.otherDeviceSetsTag(tagId(1), "Work")
        devices.otherDeviceLinks(noteOne, tagId(1))
        devices.driver.run("INSERT INTO noteTags (noteId, tagId, syncStatus) VALUES ('$noteOne', '${tagId(1)}', 'pending')")
        assertEquals(PullResult(pulledTags = 1), devices.pull())
        assertEquals(SyncStatus.SYNCED, store.tagLinks(noteOne).single().syncStatus)
    }
}
