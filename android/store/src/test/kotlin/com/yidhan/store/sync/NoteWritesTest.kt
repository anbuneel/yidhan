package com.yidhan.store.sync

import com.yidhan.core.store.noteOne
import com.yidhan.core.store.noteTwo
import com.yidhan.core.store.stranger
import com.yidhan.core.vault.VaultProcedureException
import com.yidhan.store.LocalStoreException
import com.yidhan.store.QueueOperation
import com.yidhan.store.SyncStatus
import com.yidhan.store.addTag
import com.yidhan.store.createTag
import com.yidhan.store.restoreFromTrash
import com.yidhan.store.run
import com.yidhan.store.setPinned
import java.io.IOException
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/**
 * Creates, updates and rebuilds: "conditional note writes" and "recovery from permanently blocked
 * entries" in `syncEngine.queue.test.ts` and `syncEngine.conflicts.test.ts`, and the sends of
 * `noteConflicts.test.ts` and `syncEngine.network.test.ts`. The web's names are kept where the
 * case is the same.
 */
class NoteWritesTest {
    private fun test(body: suspend TwoDevices.() -> Unit) = runTest { TwoDevices().body() }

    private val TwoDevices.lastError get() = store.queueEntries().single().lastError.orEmpty()

    /** Deleted for good elsewhere while it was edited here, as a pull or a live delete marks it (K5-3, K5-4). */
    private suspend fun TwoDevices.deletedElsewhere() {
        synced()
        edit()
        server.remove(noteOne)
        store.markInConflict(noteOne, null, now())
    }

    // Where nothing may be written

    @Test
    fun `a note in conflict is not rebuilt, whatever change finds no row`() {
        for ((name, change) in listOf<Pair<String, TwoDevices.() -> Unit>>(
            "update" to {},
            "pin" to { store.setPinned(noteOne, true, now()) },
            "trash" to { TRASHED.make(store, ::now) },
            "restore" to { METADATA_CHANGES[2].make(store, ::now) },
        )) test {
            deletedElsewhere()
            if (name != "update") driver.run("DELETE FROM syncQueue")
            change()
            val result = sync()
            assertEquals(0, result.processed + result.blocked + result.failed, name)
            assertTrue(result.conflicts > 0, name)
            assertTrue("insertNote" !in server.names, name)
            assertEquals(emptyMap(), server.notes, name)
            assertEquals(SyncStatus.CONFLICT, local.syncStatus, name)
            assertEquals(HERE, localText, name)
            assertTrue(assertNotNull(store.conflict(noteOne)).serverDeleted, name)
            assertEquals(DrainResult(), sync(), name)
        }
    }

    @Test
    fun `does not come back when its first save never had an answer`() = test {
        create(HERE)
        server.script("insertNote", Trouble.LostAnswer)
        sync()
        server.remove(noteOne)
        store.markInConflict(noteOne, null, now())
        server.requests.clear()
        assertEquals(1, sync().conflicts)
        assertEquals(listOf("note"), server.names)
    }

    @Test
    fun `does not write at all when the pre-write read fails`() = test {
        synced()
        edit()
        server.script("note", Trouble.Refused(500, "57014", "upstream timeout"))
        assertEquals(1, sync().failed)
        assertEquals(listOf("note"), server.names)
    }

    @Test
    fun `does not insert the note again when the check for it fails`() = test {
        create()
        server.script("note", Trouble.NoConnection)
        assertEquals(1, sync().failed)
        assertEquals(listOf("note"), server.names)
        assertEquals(0, store.queueEntries().single().retryCount)
    }

    @Test
    fun `does not rebuild a note when the read-back after a zero-row write fails`() = test {
        synced()
        store.setPinned(noteOne, true, now())
        server.script("updateNote", Trouble.HiddenRow)
        server.script("note", Trouble.NoConnection)
        assertEquals(1, sync().failed)
        assertEquals(listOf("updateNote", "note"), server.names)
    }

    @Test
    fun `does not rebuild a row that is still on the server`() = test {
        synced()
        store.setPinned(noteOne, true, now())
        server.script("updateNote", Trouble.HiddenRow)
        assertEquals(1, sync().failed)
        assertTrue("insertNote" !in server.names)
        assertTrue("exists on the server" in lastError)
        assertEquals(1, sync().processed)
        assertEquals(SyncStatus.SYNCED, local.syncStatus)
    }

    @Test
    fun `fails closed when a row on the server has no hash, or text in it`() {
        for (bad in listOf("content_hash" to JsonNull, "title" to JsonPrimitive("plain"), "encrypted_payload" to JsonPrimitive(""))) test {
            synced()
            edit()
            // In the read before the write, then in the read after another device got in first.
            server.update(noteOne, JsonObject(mapOf(bad)))
            assertEquals(1, sync().blocked, bad.first)
            assertEquals(listOf("note"), server.names, bad.first)
        }
        test {
            synced()
            edit()
            server.before = { if (it.name == "updateNote") server.update(noteOne, JsonObject(mapOf("content_hash" to JsonNull))) }
            assertEquals(1, sync().blocked)
            assertEquals(listOf("note", "updateNote", "note"), server.names)
        }
    }

    @Test
    fun `a queued change with text in it, or without its ciphertext, never leaves`() {
        for ((from, to) in listOf("\"content_hash\":\"" to "\"content_hash\":\"\",\"was\":\"", "\"encryption_version\":1" to "\"encryption_version\":2")) test {
            create()
            driver.run("UPDATE syncQueue SET payload = replace(payload, '$from', '$to')")
            assertEquals(1, sync().blocked)
            assertEquals(emptyList(), server.requests)
        }
    }

    @Test
    fun `another user's session writes nothing, and the change is not blamed`() = test {
        create()
        val before = store.queueEntries()
        val strangers = FakeNoteServer(stranger)
        assertEquals(LocalStoreException.Reason.WRONG_USER, assertFailsWith<LocalStoreException> { sync(strangers) }.reason)
        assertEquals(emptyList(), strangers.requests)
        server.before = { throw VaultProcedureException(VaultProcedureException.Reason.ACCOUNT_CHANGED) }
        assertTrue(sync().stopped)
        server.before = { throw IOException("fake-host.example") }
        assertEquals(1, sync().failed)
        assertEquals("No answer from the server", lastError)
        assertEquals(before.map { it.retryCount to it.payload }, store.queueEntries().map { it.retryCount to it.payload })
    }

    @Test
    fun `an update to a note deleted here sends nothing`() = test {
        synced()
        edit()
        driver.run("DELETE FROM notes")
        assertEquals(1, sync().processed)
        assertEquals(emptyList(), server.requests)
    }

    // Creates

    @Test
    fun `should process a create-note entry successfully`() = test {
        create()
        // As an import stores it.
        driver.run("UPDATE notes SET createdAt = 1768003200000, updatedAt = 1768176000000")
        assertEquals(DrainResult(processed = 1), sync())
        assertEquals(listOf("note", "insertNote"), server.names)
        val sent = server.requests.last().body!!
        assertEquals(
            setOf(
                "id", "title", "content", "pinned", "encrypted_payload", "encryption_iv", "encryption_version", "content_hash",
                "created_at", "display_updated_at",
            ),
            // Neither user_id nor updated_at: the database sets both.
            sent.keys,
        )
        assertEquals("", sent.value("title") + sent.value("content"))
        assertEquals("2026-01-10T00:00:00.000Z", sent.value("created_at"))
        assertEquals("2026-01-12T00:00:00.000Z", sent.value("display_updated_at"))
        assertEquals(BASE, serverText)
        assertEquals(SyncStatus.SYNCED, local.syncStatus)
        assertEquals(local.contentHash, local.confirmedContentHash)
        assertEquals(row.value("updated_at"), local.serverUpdatedAtRaw)
        assertEquals(local.lastSyncedAt, local.serverUpdatedAt)
        assertEquals(emptyList(), store.queueEntries())
    }

    @Test
    fun `recognises a note that is already there`() = test {
        create()
        server.script("insertNote", Trouble.LostAnswer)
        assertEquals(1, sync().failed)
        assertEquals(SyncStatus.PENDING, local.syncStatus)
        // Edited before the next try: the create confirms its own words, and the update sends the rest.
        edit()
        assertEquals(2, sync().processed)
        assertEquals(1, server.names.count { it == "insertNote" })
        assertEquals(HERE, serverText)
        assertEquals(SyncStatus.SYNCED, local.syncStatus)
    }

    @Test
    fun `is raised when a create whose answer was lost was edited elsewhere meanwhile`() = test {
        create(HERE)
        server.script("insertNote", Trouble.LostAnswer)
        sync()
        otherDeviceWrites()
        assertEquals(1, sync().conflicts)
        assertEquals(HERE, localText)
        edit("<p>more words from here</p>")
        assertEquals(1, sync().conflicts)
        assertEquals(THERE, serverText)
        assertEquals(row.value("content_hash"), store.conflict(noteOne)!!.serverContentHash)
    }

    @Test
    fun `a create that is sent again leaves a conflict as it is`() = test {
        create()
        server.script("insertNote", Trouble.LostAnswer)
        sync()
        edit()
        // The update found another device's words and left the queue. They are gone again since.
        driver.run("DELETE FROM syncQueue WHERE operation = 'update'")
        store.markInConflict(noteOne, ServerVersion(server.note(noteOne)!!), now())
        assertEquals(1, sync().conflicts)
        assertEquals(SyncStatus.CONFLICT, local.syncStatus)
    }

    @Test
    fun `a create whose row is not shown is read back, and one that is not there waits`() {
        test {
            create()
            server.script("insertNote", Trouble.HiddenRow)
            assertEquals(1, sync().processed)
            assertEquals(SyncStatus.SYNCED, local.syncStatus)
        }
        test {
            create()
            server.script("insertNote", Trouble.NoRow)
            assertEquals(1, sync().failed)
            assertTrue("did not appear" in lastError)
            assertEquals(1, sync().processed)
        }
        test {
            // Its own earlier try lands between the look and the insert.
            create()
            server.script("note", Trouble.HiddenRow)
            server.notes[noteOne.value] = JsonObject(mapOf("id" to JsonPrimitive(noteOne.value), "updated_at" to JsonPrimitive(server.now())))
            server.update(noteOne, sealed(BASE))
            driver.run("UPDATE notes SET contentHash = '${row.value("content_hash")}'")
            assertEquals(1, sync().failed)
            assertTrue("appeared" in lastError)
        }
    }

    @Test
    fun `keeps the Postgres error code in lastError so a block can be diagnosed`() = test {
        create()
        server.script("insertNote", Trouble.Refused(403, "42501", "new row violates row-level security policy for table \"notes\""))
        assertEquals(1, sync().blocked)
        assertTrue("42501" in lastError && "row-level security" in lastError)
    }

    // Conditional note writes

    @Test
    fun `filters on the exact updated_at string the read returned and succeeds`() = test {
        synced()
        val version = row.value("updated_at")!!
        edit()
        assertEquals(DrainResult(processed = 1), sync())
        assertEquals(listOf("note", "updateNote"), server.names)
        val write = server.requests.last()
        // Six digits: a parsed time has three.
        assertEquals(version, write.ifUpdatedAt)
        assertTrue(Regex("""\.\d{6}\+""").containsMatchIn(version))
        assertEquals(setOf("title", "content", "encrypted_payload", "encryption_iv", "encryption_version", "content_hash"), write.body!!.keys)
        assertEquals(HERE, serverText)
        assertEquals(SyncStatus.SYNCED, local.syncStatus)
        assertEquals(row.value("updated_at"), local.serverUpdatedAtRaw)
    }

    @Test
    fun `leaves a first-ever sync with no lastSyncedAt unfiltered`() = test {
        synced()
        driver.run("UPDATE notes SET lastSyncedAt = NULL, serverUpdatedAt = NULL, serverUpdatedAtRaw = NULL")
        edit()
        assertEquals(1, sync().processed)
        assertNull(server.requests.last().ifUpdatedAt)
    }

    @Test
    fun `still rebuilds a row that is genuinely missing after a filtered write`() = test {
        synced()
        edit()
        server.before = { if (it.name == "updateNote") server.remove(noteOne) }
        assertEquals(DrainResult(processed = 1), sync())
        assertNotNull(server.requests[1].ifUpdatedAt)
        assertEquals(listOf("note", "updateNote", "note", "note", "insertNote"), server.names)
        assertEquals(HERE, serverText)
        assertEquals(SyncStatus.SYNCED, local.syncStatus)
    }

    @Test
    fun `refuses the second of two writes over version n and shows both versions`() = test {
        synced()
        edit()
        server.before = { if (it.name == "updateNote") otherDeviceWrites() }
        assertEquals(DrainResult(conflicts = 1), sync())
        assertEquals(listOf("note", "updateNote", "note"), server.names)
        assertEquals(THERE, serverText)
        assertEquals(HERE, localText)
        assertEquals(SyncStatus.CONFLICT, local.syncStatus)
        assertEquals(row.value("content_hash"), store.conflict(noteOne)!!.serverContentHash)
        assertEquals(emptyList(), store.queueEntries())
    }

    @Test
    fun `writes again over the newer version when it holds the same content`() = test {
        synced()
        edit()
        server.before = {
            server.before = {}
            if (it.name == "note") server.before = { otherDeviceWrites(HERE); server.before = {} }
        }
        assertEquals(DrainResult(processed = 1), sync())
        val writes = server.requests.filter { it.name == "updateNote" }
        assertEquals(2, writes.size)
        assertNotEquals(writes[0].ifUpdatedAt, writes[1].ifUpdatedAt)
        assertEquals(SyncStatus.SYNCED, local.syncStatus)
    }

    @Test
    fun `retries without a reinsert when the version is unchanged but nothing matched`() = test {
        synced()
        edit()
        server.script("updateNote", Trouble.NoRow)
        assertEquals(1, sync().failed)
        assertEquals(listOf("note", "updateNote", "note"), server.names)
        assertTrue("matched no row" in lastError)
    }

    @Test
    fun `gives up for now when the row moves again and again`() = test {
        synced()
        edit()
        server.before = { if (it.name == "updateNote") otherDeviceSets("pinned", JsonPrimitive(row.value("pinned") != "true")) }
        assertEquals(1, sync().failed)
        assertEquals(2, server.names.count { it == "updateNote" })
        assertTrue("kept changing" in lastError)
        assertEquals(BASE, serverText)
    }

    @Test
    fun `does not raise a conflict when the other device changed only metadata, and keeps its change`() = test {
        synced()
        edit()
        // A choice made on the conflict screen carries these too (K5-4).
        driver.run("UPDATE syncQueue SET payload = replace(payload, '{\"title\"', '{\"pinned\":false,\"deleted_at\":null,\"title\"')")
        server.before = { if (it.name == "updateNote") { server.before = {}; otherDeviceTrashes() } }
        assertEquals(DrainResult(processed = 1), sync())
        val last = server.requests.last().body!!
        assertEquals("false", last.value("pinned"))
        assertTrue("deleted_at" !in last)
        assertNotNull(row.value("deleted_at"))
        // With no live event and no pull.
        assertNotNull(local.deletedAt)
        assertEquals(HERE, localText)
    }

    @Test
    fun `leaves local metadata alone when a newer local write for the note is queued`() = test {
        synced()
        edit()
        store.setPinned(noteOne, true, now())
        driver.run("UPDATE syncQueue SET status = 'blocked' WHERE operation = 'pin'")
        val editedAt = local.updatedAt
        server.before = { if (it.name == "updateNote") { server.before = {}; otherDeviceSets("pinned", JsonPrimitive(false)) } }
        assertEquals(1, sync().processed)
        assertTrue(local.pinned)
        assertEquals(editedAt, local.updatedAt)
    }

    // What is a conflict, and what is not

    @Test
    fun `a newer row that holds no unseen words is written over`() {
        for ((name, elsewhere) in listOf<Pair<String, TwoDevices.() -> Unit>>(
            // An import, or a write that changed nothing.
            "the time alone" to { server.update(noteOne, JsonObject(emptyMap())) },
            "a pin" to { otherDeviceSets("pinned", JsonPrimitive(true)) },
            "the same words" to { otherDeviceWrites(HERE) },
        )) test {
            synced()
            edit()
            elsewhere()
            assertEquals(DrainResult(processed = 1), sync(), name)
            assertEquals(HERE, serverText, name)
            assertEquals(row.value("pinned"), "${local.pinned}", name)
        }
    }

    @Test
    fun `another device's words are seen even in the same millisecond`() = test {
        synced()
        edit()
        val seen = row.value("updated_at")!!
        otherDeviceWrites()
        server.notes[noteOne.value] = JsonObject(row + ("updated_at" to JsonPrimitive(seen.replace(Regex("""\d{3}\+"""), "999+"))))
        assertEquals(1, sync().conflicts)
        assertEquals(THERE, serverText)
    }

    @Test
    fun `an edit is no conflict while this device's own restore waits`() = test {
        synced()
        TRASHED.make(store, ::now)
        sync()
        store.restoreFromTrash(noteOne, now())
        driver.run("UPDATE syncQueue SET status = 'blocked'")
        edit()
        assertEquals(1, sync().processed)
        assertEquals(HERE, serverText)
        assertNull(local.deletedAt)
    }

    @Test
    fun `the words last sent are known, though their answer was lost`() = test {
        synced()
        edit()
        server.script("updateNote", Trouble.LostAnswer)
        sync()
        edit("<p>more words from here</p>")
        assertEquals(DrainResult(processed = 1), sync())
        assertEquals("<p>more words from here</p>", serverText)
    }

    @Test
    fun `the words of a rebuild are known too, though its answer was lost`() {
        for (change in listOf<TwoDevices.() -> Unit>({}, { driver.run("DELETE FROM syncQueue"); store.setPinned(noteOne, true, now()) })) test {
            synced()
            edit()
            change()
            server.remove(noteOne)
            server.script("insertNote", Trouble.LostAnswer)
            assertEquals(1, sync().failed)
            edit("<p>more words from here</p>")
            assertEquals(0, sync().conflicts)
            assertEquals("<p>more words from here</p>", serverText)
            assertEquals(SyncStatus.SYNCED, local.syncStatus)
        }
    }

    @Test
    fun `a note with no words of its own takes the other device's`() = test {
        synced()
        edit()
        edit(BASE)
        // As a choice for the other version leaves it: the words here are ones the server had.
        driver.run("UPDATE notes SET contentHash = confirmedContentHash")
        otherDeviceWrites()
        driver.run("UPDATE notes SET syncStatus = 'synced'")
        assertEquals(1, sync().processed)
        assertEquals(THERE, localText)
        assertEquals(THERE, serverText)
        assertEquals(SyncStatus.SYNCED, local.syncStatus)
    }

    @Test
    fun `an edit saved while the write is on its way stays pending`() = test {
        synced()
        edit()
        server.before = { if (it.name == "updateNote") { server.before = {}; edit("<p>typed meanwhile</p>") } }
        sync()
        assertEquals(HERE, serverText)
        assertEquals(SyncStatus.PENDING, local.syncStatus)
        assertEquals(listOf(QueueOperation.UPDATE), store.queuedOperations())
        assertEquals(DrainResult(processed = 1), sync())
        assertEquals(SyncStatus.SYNCED, local.syncStatus)
    }

    // A conflict that waits

    @Test
    fun `more words from here keep the conflict, with the newest version and its first date`() = test {
        inConflict()
        val first = store.conflict(noteOne)!!
        otherDeviceWrites("<p>later words from there</p>")
        edit("<p>typed after Not now</p>")
        assertEquals(1, sync().conflicts)
        assertEquals("<p>later words from there</p>", serverText)
        assertEquals("<p>typed after Not now</p>", localText)
        val kept = store.conflict(noteOne)!!
        assertEquals(row.value("updated_at"), kept.serverUpdatedAtRaw)
        assertEquals(first.detectedAt, kept.detectedAt)
    }

    @Test
    fun `is not offered once the push has gone through`() = test {
        inConflict()
        // The other device ends up with the same words.
        otherDeviceWrites("<p>agreed</p>")
        edit("<p>agreed</p>")
        assertEquals(1, sync().processed)
        assertEquals(SyncStatus.SYNCED, local.syncStatus)
        assertNull(store.conflict(noteOne))
    }

    @Test
    fun `a new clash after an old one has its own date`() = test {
        inConflict()
        val first = store.conflict(noteOne)!!.detectedAt
        driver.run("UPDATE notes SET syncStatus = 'synced'")
        edit("<p>next</p>")
        otherDeviceWrites("<p>next there</p>")
        sync()
        assertTrue(store.conflict(noteOne)!!.detectedAt > first)
    }

    // Rebuilds

    @Test
    fun `re-creates the note instead of blocking when a change targets a row the server lost`() {
        for (change in METADATA_CHANGES + TRASHED) test {
            synced()
            if (change.startsInTrash) TRASHED.make(store, ::now).also { sync() }
            server.remove(noteOne)
            server.requests.clear()
            change.make(store, ::now)
            val result = sync()
            assertEquals(0, result.blocked + result.failed, "$change")
            assertEquals(1, server.names.count { it == "insertNote" }, "$change")
            assertEquals(BASE, serverText)
            assertEquals(row.value("deleted_at") == null, local.deletedAt == null, "$change")
            assertEquals(row.value("pinned"), "${local.pinned}", "$change")
            assertEquals(SyncStatus.SYNCED, local.syncStatus, "$change")
        }
    }

    @Test
    fun `rebuilds the row from the local record when an update finds nothing to update`() = test {
        synced()
        driver.run("UPDATE notes SET pinned = 1, createdAt = 1768003200000")
        server.remove(noteOne)
        edit()
        assertEquals(1, sync().processed)
        val sent = server.requests.last().body!!
        assertEquals("2026-01-10T00:00:00.000Z", sent.value("created_at"))
        assertEquals(isoTime(local.updatedAt), sent.value("display_updated_at"))
        assertEquals("true", sent.value("pinned"))
        assertEquals(JsonNull, sent["deleted_at"])
        assertTrue("updated_at" !in sent && "user_id" !in sent)
        assertEquals(HERE, serverText)
    }

    @Test
    fun `drops a pin whose note no longer exists on this device`() = test {
        store.pin()
        assertEquals(1, sync().processed)
        assertTrue("insertNote" !in server.names)
    }

    @Test
    fun `re-queues tag links when it rebuilds a note, even when the insert's answer is lost`() {
        for (trouble in listOf(null, Trouble.LostAnswer)) test {
            synced()
            create(id = noteTwo)
            val tag = store.createTag("Fake", now())
            store.addTag(tag, noteOne, now())
            store.addTag(tag, noteTwo, now())
            sync()
            assertEquals(2, server.links.size)
            server.remove(noteOne)
            store.setPinned(noteOne, true, now())
            trouble?.let { server.script("insertNote", it) }
            sync()
            assertEquals(SyncStatus.PENDING, store.tagLinks(noteOne).single().syncStatus)
            assertEquals(SyncStatus.SYNCED, store.tagLinks(noteTwo).single().syncStatus)
            repeat(2) { sync() }
            assertEquals(setOf("$noteOne:$tag", "$noteTwo:$tag"), server.links)
            assertEquals(SyncStatus.SYNCED, store.tagLinks(noteOne).single().syncStatus)
            assertEquals(emptyList(), store.queueEntries())
        }
    }

    @Test
    fun `retires the dead create entry once a rebuild satisfies it`() = test {
        create()
        create(id = noteTwo)
        driver.run("UPDATE syncQueue SET status = 'blocked'")
        store.setPinned(noteOne, true, now())
        assertEquals(1, sync().processed)
        assertEquals(listOf(noteTwo.value), store.queueEntries().map { it.entityId })
        assertEquals(SyncStatus.SYNCED, local.syncStatus)
        assertEquals("true", row.value("pinned"))
    }

    @Test
    fun `retries rather than blocking when a rebuilt note is not yet confirmed, and names the failure`() = test {
        synced()
        server.remove(noteOne)
        store.setPinned(noteOne, true, now())
        server.script("insertNote", Trouble.NoRow, Trouble.HiddenRow)
        assertEquals(1, sync().failed)
        assertTrue("did not appear on the server" in lastError)
        assertEquals(1, sync().processed)
        assertEquals(SyncStatus.SYNCED, local.syncStatus)
    }

    // Trouble on this device

    @Test
    fun `a disk that fails after the server has the change sends it again`() = test {
        synced()
        edit()
        driver.run("CREATE TRIGGER refuse BEFORE UPDATE OF confirmedContentHash ON notes BEGIN SELECT RAISE(ABORT, 'fake disk full'); END")
        assertEquals(1, sync().failed)
        assertEquals(HERE, serverText)
        assertEquals(1, store.queueEntries().single().retryCount)
        driver.run("DROP TRIGGER refuse")
        assertEquals(1, sync().processed)
        assertEquals(SyncStatus.SYNCED, local.syncStatus)
    }
}
