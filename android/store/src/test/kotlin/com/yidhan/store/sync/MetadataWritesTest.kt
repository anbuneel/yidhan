package com.yidhan.store.sync

import com.yidhan.core.library.LibraryTime
import com.yidhan.core.store.noteOne
import com.yidhan.core.store.noteTwo
import com.yidhan.store.QueueOperation
import com.yidhan.store.SyncStatus
import com.yidhan.store.moveToTrash
import com.yidhan.store.run
import com.yidhan.store.setPinned
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonPrimitive

/**
 * Pin, trash and restore on their way to the server, against another device's words
 * (`src/services/noteConflicts.test.ts`, whose names are kept where the case is the same).
 */
class MetadataWritesTest {
    private fun each(changes: List<MetadataChange> = METADATA_CHANGES + TRASHED, body: suspend TwoDevices.(MetadataChange) -> Unit) {
        for (change in changes) runTest {
            TwoDevices().run {
                try {
                    body(change)
                } catch (error: AssertionError) {
                    throw AssertionError("$change: ${error.message}", error)
                }
            }
        }
    }

    private suspend fun TwoDevices.syncedFor(change: MetadataChange) {
        synced()
        if (change.startsInTrash) {
            store.moveToTrash(noteOne, now())
            sync()
        }
    }

    // A conflict the reader has not settled

    @Test
    fun `stays a conflict when the note is pinned, trashed or restored, before and after the sync`() = each { change ->
        inConflict()
        // As if it had been in the trash before the conflict.
        if (change.startsInTrash) driver.run("UPDATE notes SET deletedAt = 1")
        change.make(store, ::now)
        assertEquals(SyncStatus.CONFLICT, local.syncStatus)
        val result = sync()
        assertEquals(0, result.blocked + result.failed)
        assertEquals(SyncStatus.CONFLICT, local.syncStatus)
        assertEquals(HERE, localText)
        assertEquals(THERE, serverText)
        // The kept version is the row the last of them got back.
        assertEquals(row.value("updated_at"), assertNotNull(store.conflict(noteOne)).serverUpdatedAtRaw)
    }

    @Test
    fun `stays one when it was edited first and pinned after, before the sync`() = runTest {
        TwoDevices().run {
            synced()
            otherDeviceWrites()
            edit()
            store.setPinned(noteOne, true, now())
            assertEquals(1, sync().conflicts)
            assertEquals(SyncStatus.CONFLICT, local.syncStatus)
            assertEquals(THERE, serverText)
        }
    }

    // The words another device wrote are never hidden

    @Test
    fun `is a conflict when it is changed and then edited here`() = each(METADATA_CHANGES) { change ->
        syncedFor(change)
        otherDeviceWrites()
        change.make(store, ::now)
        edit()
        assertEquals(1, sync().conflicts)
        assertEquals(THERE, serverText)
        assertEquals(HERE, localText)
        assertEquals(SyncStatus.CONFLICT, local.syncStatus)
    }

    @Test
    fun `gets the other words when it is only changed here`() = each { change ->
        syncedFor(change)
        otherDeviceWrites()
        change.make(store, ::now)
        sync()
        assertEquals(THERE, localText)
        assertEquals(SyncStatus.SYNCED, local.syncStatus)
        assertEquals(local.contentHash, local.confirmedContentHash)
        assertEquals(row.value("updated_at"), local.serverUpdatedAtRaw)
        assertEquals(row.value("pinned"), "${local.pinned}")
        assertEquals(row.value("deleted_at") == null, local.deletedAt == null)
        assertEquals(LibraryTime.parse(row.value("display_updated_at"))!!.toEpochMilli(), local.updatedAt)

        if (local.deletedAt != null) return@each
        edit()
        assertEquals(0, sync().conflicts)
        assertEquals(HERE, serverText)
    }

    @Test
    fun `the row's time is not stored over unsent words`() = runTest {
        TwoDevices().run {
            synced()
            val seen = local.serverUpdatedAtRaw
            edit()
            store.setPinned(noteOne, true, now())
            // The edit cannot go yet, and the pin goes first.
            driver.run("UPDATE syncQueue SET status = 'blocked' WHERE operation = 'update'")
            otherDeviceWrites()
            assertEquals(1, sync().processed)
            assertEquals("true", row.value("pinned"))
            assertEquals(seen, local.serverUpdatedAtRaw)
            assertEquals(HERE, localText)
            assertEquals(SyncStatus.PENDING, local.syncStatus)
            store.retryBlockedEntries(now())
            assertEquals(1, sync().conflicts)
            assertEquals(THERE, serverText)
        }
    }

    @Test
    fun `an edit back to the words the server had is still unsent`() = runTest {
        TwoDevices().run {
            synced()
            edit()
            edit(BASE)
            store.setPinned(noteOne, true, now())
            driver.run("UPDATE syncQueue SET status = 'blocked' WHERE operation = 'update'")
            otherDeviceWrites()
            sync()
            assertEquals(BASE, localText)
        }
    }

    @Test
    fun `words with nothing queued to send them are not replaced`() = runTest {
        TwoDevices().run {
            synced()
            edit()
            driver.run("DELETE FROM syncQueue")
            store.setPinned(noteOne, true, now())
            otherDeviceWrites()
            sync()
            assertEquals(HERE, localText)
            assertEquals(SyncStatus.PENDING, local.syncStatus)
        }
    }

    @Test
    fun `keeps the fade that waits behind the pin when the pin brings the other words`() = runTest {
        TwoDevices().run {
            synced()
            otherDeviceWrites()
            store.setPinned(noteOne, true, now())
            store.moveToTrash(noteOne, now())
            driver.run("UPDATE syncQueue SET status = 'blocked' WHERE operation = 'soft_delete'")
            sync()
            assertEquals(THERE, localText)
            assertTrue(local.pinned)
            assertNotNull(local.deletedAt)
            assertEquals(SyncStatus.PENDING, local.syncStatus)
        }
    }

    @Test
    fun `is faded here too when the other device faded it and it is only pinned here`() = runTest {
        TwoDevices().run {
            synced()
            otherDeviceTrashes()
            store.setPinned(noteOne, true, now())
            sync()
            assertNotNull(local.deletedAt)
        }
    }

    @Test
    fun `is a conflict when the other device faded it and it is pinned, then edited here`() = runTest {
        TwoDevices().run {
            synced()
            otherDeviceTrashes()
            store.setPinned(noteOne, true, now())
            edit()
            assertEquals(1, sync().conflicts)
            assertNull(local.deletedAt)
            assertNotNull(store.conflict(noteOne)!!.serverDeletedAt)
        }
    }

    @Test
    fun `takes a pin the other device made, when it is restored and edited here`() = runTest {
        TwoDevices().run {
            synced()
            otherDeviceSets("pinned", JsonPrimitive(true))
            TRASHED.make(store, ::now)
            METADATA_CHANGES[1].make(store, ::now)
            edit()
            assertEquals(0, sync().conflicts)
            assertEquals(HERE, serverText)
            assertTrue(local.pinned)
            assertEquals(SyncStatus.SYNCED, local.syncStatus)
        }
    }

    @Test
    fun `sends the words with no conflict when nobody else wrote`() = runTest {
        TwoDevices().run {
            synced()
            store.setPinned(noteOne, true, now())
            edit()
            assertEquals(DrainResult(processed = 2), sync())
            assertEquals(HERE, serverText)
            assertTrue(local.pinned)
            assertEquals(SyncStatus.SYNCED, local.syncStatus)
        }
    }

    // What goes out

    @Test
    fun `each sends one column and nothing about the words`() = runTest {
        TwoDevices().run {
            synced()
            store.setPinned(noteOne, true, now())
            sync()
            TRASHED.make(store, ::now)
            val trashedAt = local.deletedAt!!
            sync()
            METADATA_CHANGES[1].make(store, ::now)
            sync()
            assertEquals(
                listOf(
                    mapOf("pinned" to JsonPrimitive(true)),
                    mapOf("deleted_at" to JsonPrimitive(isoTime(trashedAt))),
                    mapOf("deleted_at" to JsonNull),
                ),
                server.requests.map { it.body!!.toMap() },
            )
            assertTrue(server.requests.all { it.name == "updateNote" && it.ifUpdatedAt == null })
            assertEquals("2027-01-15T08:00:03.000Z", isoTime(1_800_000_003_000))
        }
    }

    @Test
    fun `a row with text in it is refused, and nothing is stored`() = runTest {
        TwoDevices().run {
            synced()
            otherDeviceSets("title", JsonPrimitive("plain"))
            store.setPinned(noteOne, true, now())
            val before = local
            assertEquals(1, sync().blocked)
            assertEquals(before, local)
            assertTrue("plaintext" in store.queueEntries().single().lastError!!)
        }
    }

    @Test
    fun `another note is left alone`() = runTest {
        TwoDevices().run {
            synced()
            synced(noteTwo)
            val before = store.note(noteTwo)
            store.setPinned(noteOne, true, now())
            sync()
            assertEquals(before, store.note(noteTwo))
            assertEquals(emptyList<QueueOperation>(), store.queuedOperations())
        }
    }
}
