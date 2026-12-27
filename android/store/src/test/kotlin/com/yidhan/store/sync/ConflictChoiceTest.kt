package com.yidhan.store.sync

import com.yidhan.core.conflict.ConflictChoice
import com.yidhan.core.conflict.ConflictChoice.BOTH
import com.yidhan.core.conflict.ConflictChoice.LOCAL
import com.yidhan.core.conflict.ConflictChoice.SERVER
import com.yidhan.core.conflict.ConflictPreview
import com.yidhan.core.conflict.ConflictVersion
import com.yidhan.core.crypto.KeyWipedException
import com.yidhan.core.crypto.NoteText
import com.yidhan.core.session.HeldKeys
import com.yidhan.core.store.fakeKey
import com.yidhan.core.store.noteOne
import com.yidhan.core.store.noteTwo
import com.yidhan.core.store.stranger
import com.yidhan.store.LocalStoreException
import com.yidhan.store.QueueOperation
import com.yidhan.store.SyncStatus
import com.yidhan.store.addTag
import com.yidhan.store.createTag
import com.yidhan.store.deletePermanently
import com.yidhan.store.everything
import com.yidhan.store.moveToTrash
import com.yidhan.store.restoreFromTrash
import com.yidhan.store.run
import com.yidhan.store.setPinned
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFails
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

private const val THIRD = "<p>third edit</p>"

/**
 * A conflict that waits, and the reader's choice (`src/services/noteConflicts.test.ts`,
 * `src/hooks/useSyncEngine.test.ts`, `SyncConflictTests.swift`).
 */
@OptIn(ExperimentalCoroutinesApi::class)
class ConflictChoiceTest {
    private fun each(body: suspend TwoDevices.(ConflictChoice) -> Unit) {
        for (choice in ConflictChoice.entries) runTest {
            try {
                TwoDevices().body(choice)
            } catch (error: AssertionError) {
                throw AssertionError("$choice: ${error.message}", error)
            }
        }
    }

    /** Edited here, and deleted for good on the other device. */
    private suspend fun TwoDevices.deletedElsewhere() {
        synced()
        edit()
        server.remove(noteOne)
        assertEquals(listOf(true), live())
        server.requests.clear()
    }

    // What must not settle a conflict, or open its screen

    @Test
    fun `is not opened again by later syncs after Not now, even when the note is edited, and is offered with the new words`() = runTest {
        TwoDevices().run {
            inConflict()
            assertEquals(listOf(noteOne), store.openConflicts())
            store.dismissConflict(noteOne)
            assertEquals(emptyList(), store.openConflicts())
            edit("<p>more words from here</p>")
            assertEquals(1, sync().conflicts)
            otherDeviceWrites(THIRD)
            fullSync()
            store.setPinned(noteOne, true, now())
            fullSync()
            store.moveToTrash(noteOne, now())
            store.restoreFromTrash(noteOne, now())
            fullSync()
            live()
            assertEquals(emptyList(), store.openConflicts())
            assertEquals(SyncStatus.CONFLICT, local.syncStatus)

            store.offerConflicts()
            assertEquals(listOf(noteOne), store.openConflicts())
            assertEquals(ConflictVersion.Opened(NoteText("t", "<p>more words from here</p>")), preview().local)
            assertEquals(ConflictVersion.Opened(NoteText("t", THIRD)), preview().server)
        }
    }

    @Test
    fun `opens again when the note is opened, but not for another note`() = runTest {
        TwoDevices().run {
            inConflict()
            store.dismissConflict(noteOne)
            store.offerConflicts(noteTwo)
            assertEquals(emptyList(), store.openConflicts())
            store.offerConflicts(noteOne)
            assertEquals(listOf(noteOne), store.openConflicts())
        }
    }

    @Test
    fun `opens for a new clash after an old quiet one has ended`() = runTest {
        TwoDevices().run {
            inConflict()
            store.dismissConflict(noteOne)
            otherDeviceWrites("<p>agreed</p>")
            edit("<p>agreed</p>")
            sync()
            assertEquals(SyncStatus.SYNCED, local.syncStatus)
            assertNull(store.conflict(noteOne))
            edit()
            otherDeviceWrites()
            sync()
            assertEquals(listOf(noteOne), store.openConflicts())
        }
    }

    @Test
    fun `a preview writes nothing`() = runTest {
        TwoDevices().run {
            inConflict()
            val before = driver.everything()
            assertEquals(ConflictVersion.Opened(NoteText("t", HERE)), preview().local)
            assertEquals(ConflictVersion.Opened(NoteText("t", THERE)), preview().server)
            assertEquals(before, driver.everything())
            assertEquals(emptyList(), server.names)
            assertNull(store.conflictPreview(noteTwo, held))
        }
    }

    // A choice that must write nothing

    @Test
    fun `writes nothing when the other device's version changed since the screen opened`() = each { choice ->
        for (change in listOf<suspend () -> Unit>({ otherDeviceWrites(THIRD) }, { otherDeviceTrashes() }, { server.remove(noteOne) })) {
            inConflict()
            val shown = preview()
            change()
            live()
            val before = driver.everything()
            assertEquals(ConflictResult.CHANGED, resolve(choice, shown))
            assertEquals(before, driver.everything())
            assertEquals(emptyList(), server.names)
            // As new, for the next change.
            driver.run("DELETE FROM notes")
            driver.run("DELETE FROM noteConflicts")
            server.remove(noteOne)
        }
    }

    @Test
    fun `is asked again when this device's words changed`() = each { choice ->
        inConflict()
        val shown = preview()
        edit(THIRD)
        assertEquals(ConflictResult.CHANGED, resolve(choice, shown))
        assertEquals(THIRD, localText)
        assertEquals(emptyList(), copies())
    }

    @Test
    fun `does nothing when the conflict was settled already`() = each { choice ->
        inConflict()
        val shown = preview()
        resolve(LOCAL, shown)
        sync()
        val before = driver.everything()
        assertEquals(ConflictResult.RESOLVED, resolve(choice, shown))
        assertEquals(before, driver.everything())
    }

    @Test
    fun `a version that does not open cannot be chosen, dropped or copied`() = each { choice ->
        for (column in listOf("notes SET encryptedPayload", "noteConflicts SET serverEncryptedPayload")) {
            inConflict()
            driver.run("UPDATE $column = 'AAAA'")
            assertFalse(preview().canChoose)
            val before = driver.everything()
            assertFailsWith<IllegalStateException> { resolve(choice) }
            assertEquals(before, driver.everything())
            driver.run("DELETE FROM notes")
            driver.run("DELETE FROM noteConflicts")
            server.remove(noteOne)
        }
    }

    @Test
    fun `a choice that fails part way leaves everything as it was, and works the second time`() = each { choice ->
        inConflict()
        val before = driver.everything()
        store.betweenRowAndQueue = { error("fake full disk") }
        assertFailsWith<IllegalStateException> { resolve(choice) }
        assertEquals(before, driver.everything())
        store.betweenRowAndQueue = {}
        assertEquals(ConflictResult.RESOLVED, resolve(choice))
        assertEquals(1, copies().size)
    }

    @Test
    fun `needs the open vault of the same user`() = each { choice ->
        inConflict()
        val shown = preview()
        val before = driver.everything()
        val wiped = fakeKey().also { it.wipe() }
        assertFailsWith<KeyWipedException> { store.conflictPreview(noteOne, HeldKeys(wiped, held.userId)) }
        assertFailsWith<LocalStoreException> { store.conflictPreview(noteOne, HeldKeys(fakeKey(), stranger)) }
        assertFails { store.resolveConflict(shown, choice, HeldKeys(wiped, held.userId), now()) }
        assertFailsWith<LocalStoreException> { store.resolveConflict(shown, choice, HeldKeys(fakeKey(), stranger), now()) }
        assertEquals(before, driver.everything())
    }

    // The choice

    @Test
    fun `reaches the server, and the other words are kept as a copy`() = each { choice ->
        inConflict()
        assertEquals(ConflictResult.RESOLVED, resolve(choice))
        // Nothing is sent by the choice itself.
        assertEquals(emptyList(), server.names)
        assertEquals(DrainResult(processed = 2), sync())
        val kept = if (choice == LOCAL) HERE else THERE
        assertEquals(kept, serverText)
        assertEquals(kept, localText)
        assertEquals(SyncStatus.SYNCED, local.syncStatus)
        val other = if (choice == LOCAL) THERE else HERE
        val suffix = if (choice == BOTH) " (copy)" else " (conflict copy)"
        assertEquals(listOf(NoteText("t$suffix", other)), copies())
        assertEquals(emptyList(), store.openConflicts())
        assertNull(store.conflict(noteOne))
        assertEquals(2, server.notes.size)
        live()
        // The first settles the dates the server gave.
        pull()
        assertEquals(PullResult(), pull())
    }

    @Test
    fun `does not lose a third edit this device has not heard of`() = each { choice ->
        inConflict()
        val shown = preview()
        otherDeviceWrites(THIRD)
        assertEquals(ConflictResult.RESOLVED, resolve(choice, shown))
        val result = sync()
        assertEquals(THIRD, serverText)
        if (choice == LOCAL) {
            // Both sides have words the other lacks: ask again.
            assertEquals(1, result.conflicts)
            assertEquals(HERE, localText)
            assertEquals(listOf(noteOne), store.openConflicts())
            resolve(LOCAL)
            sync()
            assertEquals(HERE, serverText)
            assertEquals(listOf(THERE, THIRD), copies().map { it.content })
        } else {
            // The reader gave this note to the other device, so its newest words are the ones.
            assertEquals(0, result.conflicts)
            assertEquals(THIRD, localText)
            assertEquals(listOf(HERE), copies().map { it.content })
        }
    }

    @Test
    fun `a third edit that comes live before the send is handled the same way`() = each { choice ->
        inConflict()
        resolve(choice)
        otherDeviceWrites(THIRD)
        assertEquals(listOf(false), live())
        assertEquals(if (choice == LOCAL) 1 else 0, sync().conflicts)
        assertEquals(THIRD, serverText)
        assertEquals(if (choice == LOCAL) HERE else THIRD, localText)
    }

    @Test
    fun `restores a faded server note when keeping the local version`() = runTest {
        for (editsAfter in listOf(false, true)) TwoDevices().run {
            synced()
            otherDeviceSets("pinned", JsonPrimitive(true))
            edit()
            otherDeviceTrashes()
            assertEquals(1, sync().conflicts)
            assertTrue(preview().isFadedElsewhere)
            resolve(LOCAL)
            // An edit before the send takes the place of the queued words only.
            if (editsAfter) edit(THIRD)
            assertEquals(DrainResult(processed = 4), sync())
            assertEquals(if (editsAfter) THIRD else HERE, serverText)
            assertNull(row.value("deleted_at"))
            assertEquals("false", row.value("pinned"))
            assertEquals(SyncStatus.SYNCED, local.syncStatus)
            assertEquals(false to null, local.pinned to local.deletedAt)
        }
    }

    @Test
    fun `accepting a fade puts the note in the trash here too`() = runTest {
        TwoDevices().run {
            synced()
            edit()
            otherDeviceTrashes()
            sync()
            resolve(SERVER)
            assertNotNull(local.deletedAt)
            sync()
            assertNotNull(row.value("deleted_at"))
            assertEquals(BASE, localText)
            assertEquals(listOf(HERE), copies().map { it.content })
        }
    }

    @Test
    fun `a note in the trash here stays there when its version is kept`() = runTest {
        TwoDevices().run {
            inConflict()
            store.moveToTrash(noteOne, now())
            driver.run("UPDATE syncQueue SET status = 'blocked'")
            resolve(LOCAL)
            sync()
            assertNotNull(local.deletedAt)
            assertNotNull(row.value("deleted_at"))
            assertEquals(HERE, serverText)
            assertEquals(QueueCounts(0, 0), store.queueCounts())
        }
    }

    @Test
    fun `for the other version keeps a pin made here after the conflict`() = runTest {
        TwoDevices().run {
            inConflict()
            store.setPinned(noteOne, true, now())
            sync()
            resolve(SERVER)
            sync()
            assertEquals("true", row.value("pinned"))
            assertTrue(local.pinned)
            assertEquals(THERE, localText)
        }
    }

    @Test
    fun `is not asked again when only a pin changed, and the pin is kept`() = each { choice ->
        inConflict()
        val shown = preview()
        otherDeviceSets("pinned", JsonPrimitive(true))
        live()
        assertEquals(ConflictResult.RESOLVED, resolve(choice, shown))
        assertEquals(0, sync().conflicts)
        assertEquals((choice != LOCAL).toString(), row.value("pinned"))
        assertEquals(choice != LOCAL, local.pinned)
    }

    @Test
    fun `for the other version wins over words from here that landed late`() = runTest {
        TwoDevices().run {
            inConflict()
            val shown = preview()
            // A write sent before the conflict was found, whose answer was lost.
            server.update(noteOne, sealed(HERE))
            driver.run("UPDATE notes SET sentContentHash = contentHash")
            resolve(SERVER, shown)
            assertEquals(0, sync().conflicts)
            assertEquals(THERE, serverText)
            assertEquals(THERE, localText)
        }
    }

    /** `syncEngine.queue.test.ts`. The send that is on its way has left the queue as far as it is concerned. */
    @Test
    fun `queues the selected server version after an already-dequeued stale update has finished`() = runTest {
        TwoDevices().run {
            inConflict()
            val shown = preview()
            edit("<p>stale</p>")
            driver.run("UPDATE notes SET contentHash = '${shown.shown.localHash}'")
            val gate = CompletableDeferred<Unit>()
            val order = mutableListOf<String>()
            val transport = FakeTransport { _, _ ->
                gate.await()
                order += "sent"
                SendOutcome.Processed
            }
            val engine = drainOf(store, transport)
            val stale = async { engine.drain() }
            runCurrent()
            val choice = async { engine.resolveConflict(shown, SERVER, held).also { order += "chosen" } }
            runCurrent()
            assertEquals(1, transport.sent.size)
            assertEquals(SyncStatus.CONFLICT, local.syncStatus)
            gate.complete(Unit)
            assertEquals(1, stale.await().processed)
            assertEquals(ConflictResult.RESOLVED, choice.await())
            assertEquals(listOf("sent", "chosen"), order)
            assertEquals(listOf(QueueOperation.CREATE, QueueOperation.UPDATE), store.queuedOperations())
            assertTrue(row.value("content_hash")!! in store.queueEntries().last().payload)
        }
    }

    @Test
    fun `a long title is cut to fit its suffix`() = runTest {
        TwoDevices().run {
            inConflict()
            val shown = preview()
            val long = ConflictPreview(noteOne, ConflictVersion.Opened(NoteText("x".repeat(185) + "🌿".repeat(7), HERE)), shown.server, 0, 0, shown.shown)
            resolve(SERVER, long)
            // 184 fit. The 185th letter would be, and an emoji is never cut in half.
            assertEquals("x".repeat(184) + " (conflict copy)", copies().single().title)
        }
    }

    // Deleted for good on the other device

    /** Edited here and faded there. This device has asked, and the live stream misses the delete that follows. */
    private suspend fun TwoDevices.fadedThenDeletedUnheard() {
        synced()
        edit()
        otherDeviceTrashes()
        assertEquals(1, fullSync().push!!.conflicts)
        assertTrue(preview().isFadedElsewhere)
        server.remove(noteOne)
        server.changes.clear()
    }

    @Test
    fun `a pull that finds the note gone says deleted, and no longer faded`() = runTest {
        TwoDevices().run {
            fadedThenDeletedUnheard()
            val asked = store.conflict(noteOne)!!.detectedAt
            // Kept, so not a deleted note.
            assertEquals(PullResult(), pull())
            assertTrue(preview().isDeletedElsewhere)
            assertFalse(preview().isFadedElsewhere)
            assertEquals(HERE, localText)
            assertEquals(SyncStatus.CONFLICT, local.syncStatus)
            assertEquals(asked, store.conflict(noteOne)!!.detectedAt)
            assertEquals(listOf(noteOne), store.openConflicts())
            // Nothing is left to do for the next one.
            val before = driver.everything()
            assertEquals(PullResult(), pull())
            assertEquals(before, driver.everything())
            assertEquals(emptyMap(), server.notes)
        }
    }

    @Test
    fun `a pull that finds the note gone does not open the screen again after Not now`() = runTest {
        TwoDevices().run {
            fadedThenDeletedUnheard()
            store.dismissConflict(noteOne)
            repeat(2) { fullSync() }
            assertEquals(emptyList(), store.openConflicts())
            assertTrue(preview().isDeletedElsewhere)
            // As Refresh does.
            store.offerConflicts()
            fullSync()
            assertEquals(listOf(noteOne), store.openConflicts())
            assertTrue(preview().isDeletedElsewhere)
        }
    }

    @Test
    fun `a choice made from the faded version is asked again once a pull has found the note gone`() = each { choice ->
        fadedThenDeletedUnheard()
        val shown = preview()
        pull()
        val before = driver.everything()
        assertEquals(ConflictResult.CHANGED, resolve(choice, shown))
        assertEquals(before, driver.everything())

        assertEquals(ConflictResult.RESOLVED, resolve(choice))
        fullSync()
        fullSync()
        assertEquals(if (choice == LOCAL) HERE else null, store.note(noteOne)?.let { localText })
        assertEquals(choice == LOCAL, noteOne.value in server.notes)
        assertEquals(if (choice == BOTH) listOf(NoteText("t (copy)", HERE)) else emptyList(), copies())
    }

    /** The delete can always come after the last pull. The send then makes the note again, and no version is lost. */
    @Test
    fun `a choice made before any pull has heard of the delete loses no words`() = each { choice ->
        fadedThenDeletedUnheard()
        assertEquals(ConflictResult.RESOLVED, resolve(choice))
        // The pull before the send must not take the note for a deleted one.
        assertEquals(0, fullSync().push!!.conflicts)
        fullSync()
        assertEquals(if (choice == LOCAL) HERE else BASE, localText)
        assertEquals(localText, serverText)
        assertEquals(SyncStatus.SYNCED, local.syncStatus)
        // The other device's version was the faded one, so it comes back faded.
        assertEquals(choice != LOCAL, local.deletedAt != null)
        assertEquals(choice != LOCAL, row.value("deleted_at") != null)
        assertEquals(listOf(if (choice == LOCAL) BASE else HERE), copies().map { it.content })
        assertEquals(2, server.notes.size)
    }

    @Test
    fun `comes back with its pin and its tags when the reader restores it`() = runTest {
        TwoDevices().run {
            create()
            val tag = store.createTag("Work", now())
            store.addTag(tag, noteOne, now())
            store.setPinned(noteOne, true, now())
            sync()
            edit()
            server.changes.clear()
            server.remove(noteOne)
            live()
            assertTrue(preview().isDeletedElsewhere)
            assertEquals(ConflictResult.RESOLVED, resolve(LOCAL))
            assertEquals(emptyList(), copies())
            assertEquals(DrainResult(processed = 2), sync())
            assertEquals(HERE, serverText)
            assertEquals("true", row.value("pinned"))
            assertEquals(setOf("$noteOne:$tag"), server.links)
            assertEquals(SyncStatus.SYNCED, local.syncStatus)
            live()
            pull()
            assertEquals(PullResult(), pull())
        }
    }

    @Test
    fun `leaves the library when the reader accepts the deletion, with a copy only for both`() = runTest {
        for (choice in listOf(SERVER, BOTH)) TwoDevices().run {
            deletedElsewhere()
            store.setPinned(noteOne, true, now())
            store.addTag(store.createTag("Work", now()), noteOne, now())
            resolve(choice)
            assertNull(store.note(noteOne))
            assertEquals(emptyList(), store.openConflicts())
            assertEquals(emptyList(), store.tagLinks(noteOne))
            sync()
            assertFalse(noteOne.value in server.notes)
            assertEquals(if (choice == BOTH) listOf(NoteText("t (copy)", HERE)) else emptyList(), copies())
        }
    }

    @Test
    fun `stays quiet after Not now, through more edits, and does not come back by itself`() = runTest {
        TwoDevices().run {
            deletedElsewhere()
            store.dismissConflict(noteOne)
            edit("<p>more words from here</p>")
            repeat(2) { fullSync() }
            assertEquals(emptyList(), store.openConflicts())
            assertEquals(emptyMap(), server.notes)
            assertTrue(store.conflict(noteOne)!!.serverDeleted)
        }
    }

    @Test
    fun `a note another device brings back shows its words`() = runTest {
        TwoDevices().run {
            deletedElsewhere()
            otherDeviceMakes(THERE, noteOne)
            assertEquals(listOf(true), live())
            assertEquals(ConflictVersion.Opened(NoteText("t", THERE)), preview().server)
        }
    }

    @Test
    fun `a kept version with text in it is refused`() = runTest {
        TwoDevices().run {
            synced()
            driver.run("UPDATE notes SET syncStatus = 'conflict'")
            server.update(noteOne, JsonObject(sealed(THERE) + ("title" to JsonPrimitive("Plain")) + ("deleted_at" to JsonNull)))
            assertEquals(listOf(false), live())
            assertNull(store.conflict(noteOne))
            assertFailsWith<IllegalStateException> { preview() }
        }
    }
}
