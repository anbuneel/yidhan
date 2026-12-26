package com.yidhan.store.sync

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.store.noteOne
import com.yidhan.store.SyncStatus
import com.yidhan.store.addTag
import com.yidhan.store.createTag
import com.yidhan.store.deleteTag
import com.yidhan.store.removeTag
import com.yidhan.store.renameTag
import com.yidhan.store.run
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/** Tags and their links on their way to the server (`processTagOperation`, `processNoteTagOperation`). */
class TagWritesTest {
    private fun test(body: suspend TwoDevices.() -> Unit) = runTest { TwoDevices().body() }

    private fun TwoDevices.otherDeviceTags(id: LowercaseUuid, name: String, color: String = "gold") {
        server.tags[id.value] = JsonObject(
            mapOf("id" to id.value, "name" to name, "color" to color, "created_at" to server.now(), "updated_at" to server.now()).mapValues { JsonPrimitive(it.value) },
        )
    }

    private suspend fun TwoDevices.syncedTag(name: String) = store.createTag(name, now()).also {
        sync()
        server.requests.clear()
    }

    private fun TwoDevices.nameOnServer(id: LowercaseUuid) = server.tags[id.value]?.value("name")

    // Where nothing may be written, or lost

    @Test
    fun `does not insert a tag again when the check for it fails`() = test {
        store.createTag("Work", now())
        server.script("tag", Trouble.NoConnection)
        assertEquals(1, sync().failed)
        assertEquals(listOf("tag"), server.names)
    }

    @Test
    fun `a write whose row is not shown never deletes the tag here`() {
        for (request in listOf("insertTag", "updateTag")) test {
            val tag = if (request == "insertTag") store.createTag("Work", now()) else syncedTag("Work").also { store.renameTag(it, "Job", now()) }
            server.script(request, Trouble.HiddenRow)
            sync()
            assertNotNull(store.tag(tag), request)
            sync()
            assertEquals(SyncStatus.SYNCED, store.tag(tag)!!.syncStatus, request)
            assertEquals(store.tag(tag)!!.name, nameOnServer(tag), request)
        }
    }

    @Test
    fun `a new tag does not take over a tag whose own rename or delete frees its name`() {
        for ((name, free) in listOf<Pair<String, TwoDevices.(LowercaseUuid) -> Unit>>(
            "rename" to { store.renameTag(it, "Job", now()) },
            "delete" to { store.deleteTag(it, now()) },
        )) for (isSentFirst in listOf(false, true)) test {
            val old = syncedTag("Work")
            free(old)
            val new = store.createTag("Work", now())
            // Both go in one batch. The other write can land before or after this one looks.
            if (isSentFirst) server.before = { request -> if (request.name == "tagNamed") { server.before = {}; sendOnly(old) } }
            val first = sync()
            assertEquals(1, first.failed, "$name $isSentFirst $first")
            assertEquals(0, first.blocked, "$name $isSentFirst")
            sync()
            assertEquals("Work", nameOnServer(new), "$name $isSentFirst")
            assertEquals(if (name == "rename") "Job" else null, nameOnServer(old), "$name $isSentFirst")
            assertEquals(SyncStatus.SYNCED, store.tag(new)!!.syncStatus)
        }
    }

    /** The queued write for [tag], as another send in the batch: it lands and leaves the queue. */
    private suspend fun TwoDevices.sendOnly(tag: LowercaseUuid) {
        val entry = store.queueEntries().single { it.entityId == tag.value }
        store.record(ServerSyncTransport(store, server).send(entry), entry, now())
    }

    @Test
    fun `a new tag waits for Retry when the change that frees its name is blocked`() = test {
        val old = syncedTag("Work")
        store.renameTag(old, "Job", now())
        driver.run("UPDATE syncQueue SET status = 'blocked'")
        val new = store.createTag("Work", now())
        assertEquals(1, sync().blocked)
        assertEquals("Work", store.tag(new)!!.name)
        store.retryBlockedEntries(now())
        repeat(2) { sync() }
        assertEquals(listOf("Job", "Work"), listOf(old, new).map { nameOnServer(it) })
    }

    @Test
    fun `a rename to another device's name is blocked, and changes no tag`() = test {
        val tag = syncedTag("Work")
        otherDeviceTags(tagId(9), "Job")
        store.renameTag(tag, "Job", now())
        assertEquals(1, sync().blocked)
        assertTrue("23505" in store.queueEntries().single().lastError!!)
        assertNotNull(store.tag(tag))
        assertNull(store.tag(tagId(9)))
    }

    @Test
    fun `a rename that waits keeps the tag pending while an earlier write lands`() = test {
        val tag = store.createTag("Work", now())
        server.before = { if (it.name == "insertTag") { server.before = {}; store.renameTag(tag, "Job", now()) } }
        sync()
        assertEquals(SyncStatus.PENDING, store.tag(tag)!!.syncStatus)
        assertEquals("Work", nameOnServer(tag))
        sync()
        assertEquals("Job", nameOnServer(tag))
        assertEquals(SyncStatus.SYNCED, store.tag(tag)!!.syncStatus)
    }

    // What is sent

    @Test
    fun `should process a create-tag entry successfully`() = test {
        val tag = store.createTag("Work", now())
        assertEquals(DrainResult(processed = 1), sync())
        assertEquals(listOf("tag", "insertTag"), server.names)
        assertEquals(
            JsonObject(mapOf("id" to tag.value, "name" to "Work", "color" to "stone").mapValues { JsonPrimitive(it.value) }),
            server.requests.last().body,
        )
        val stored = store.tag(tag)!!
        assertEquals(SyncStatus.SYNCED, stored.syncStatus)
        // From created_at, when the row has no updated_at.
        assertNotNull(stored.serverUpdatedAt)
    }

    @Test
    fun `recognises a tag that is already there`() = test {
        store.createTag("Work", now())
        server.script("insertTag", Trouble.LostAnswer)
        assertEquals(1, sync().failed)
        assertEquals(1, sync().processed)
        assertEquals(1, server.names.count { it == "insertTag" })
    }

    @Test
    fun `a tag another device named first is taken, with this device's links`() = test {
        synced()
        val own = store.createTag("Work", now())
        store.addTag(own, noteOne, now())
        otherDeviceTags(tagId(9), "Work", color = "a colour from later")
        sync()
        assertNull(store.tag(own))
        val adopted = store.tag(tagId(9))!!
        assertEquals("Work" to "stone", adopted.name to adopted.color)
        assertEquals(listOf(tagId(9).value), store.tagLinks(noteOne).map { it.tagId })
        sync()
        assertEquals(setOf("$noteOne:${tagId(9)}"), server.links)
        assertEquals(SyncStatus.SYNCED, store.tagLinks(noteOne).single().syncStatus)
        assertEquals(QueueCounts(0, 0), store.queueCounts())
        assertTrue(server.requests.none { it.name == "deleteTag" })
    }

    @Test
    fun `a new tag renamed here first keeps its new name when another device has the old one`() {
        for (whileSending in listOf(false, true)) test {
            synced()
            val own = store.createTag("Work", now())
            store.addTag(own, noteOne, now())
            otherDeviceTags(tagId(9), "Work")
            if (whileSending) {
                server.before = { if (it.name == "tagNamed") { server.before = {}; store.renameTag(own, "Job", now()) } }
            } else {
                store.renameTag(own, "Job", now())
            }
            repeat(3) { sync() }
            assertEquals("Job", store.tag(own)?.name, "$whileSending")
            assertEquals("Job", nameOnServer(own), "$whileSending")
            assertEquals(setOf("$noteOne:$own"), server.links, "$whileSending")
            assertEquals(QueueCounts(0, 0), store.queueCounts(), "$whileSending")
        }
    }

    @Test
    fun `a tag the server has lost goes here too, with its links and their changes`() = test {
        synced()
        val tag = syncedTag("Work")
        store.addTag(tag, noteOne, now())
        store.renameTag(tag, "Job", now())
        server.tags.clear()
        sync()
        assertNull(store.tag(tag))
        assertEquals(emptyList(), store.tagLinks(noteOne))
        assertEquals(emptyList(), store.queueEntries())
    }

    @Test
    fun `a link is added, removed and deleted with its tag`() = test {
        synced()
        val tag = store.createTag("Work", now())
        store.addTag(tag, noteOne, now())
        sync()
        assertEquals(setOf("$noteOne:$tag"), server.links)
        store.removeTag(tag, noteOne, now())
        sync()
        assertEquals(emptySet(), server.links)
        store.addTag(tag, noteOne, now())
        sync()
        store.deleteTag(tag, now())
        sync()
        assertEquals(emptyMap(), server.tags)
        assertEquals(emptySet(), server.links)
        assertEquals(emptyList(), store.queueEntries())
    }

    @Test
    fun `leaves a note-tag insert pending when its parent row has not synced yet`() = test {
        store.addTag()
        assertEquals(1, sync().failed)
        assertTrue("23503" in store.queueEntries().single().lastError!!)
    }
}
