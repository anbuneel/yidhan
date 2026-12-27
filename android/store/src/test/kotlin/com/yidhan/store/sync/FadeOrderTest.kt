package com.yidhan.store.sync

import com.yidhan.core.conflict.ConflictChoice
import com.yidhan.core.store.fakeWrite
import com.yidhan.core.store.noteOne
import com.yidhan.store.SyncStatus
import com.yidhan.store.saveOver
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest

/**
 * A note edited here without a connection and faded on another device. When the fade reaches the
 * server decides whether the reader is asked (`client-contract.md`, "Writes"). The words from here
 * are kept each time.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class FadeOrderTest {
    private val devices = TwoDevices()
    private val store get() = devices.store
    private val server get() = devices.server

    private suspend fun edited() {
        devices.synced()
        devices.pull()
        devices.edit()
    }

    /** Fades the note there as the first request of [name] arrives, before it is answered. */
    private fun fadeAt(name: String) {
        server.before = { request ->
            if (request.name == name) {
                server.before = {}
                devices.otherDeviceTrashes()
            }
        }
    }

    private fun assertAsks() {
        assertEquals(listOf(noteOne), store.openConflicts())
        assertTrue(devices.preview().isFadedElsewhere)
        assertEquals(HERE, devices.localText)
        assertNull(devices.local.deletedAt)
        assertEquals(BASE, devices.serverText)
    }

    /** In Faded notes on both, with the words from here. */
    private fun assertFadedWithNoQuestion() {
        assertEquals(emptyList(), store.openConflicts())
        assertEquals(SyncStatus.SYNCED, devices.local.syncStatus)
        assertNotNull(devices.local.deletedAt)
        assertNotNull(devices.row.value("deleted_at"))
        assertEquals(HERE, devices.localText)
        assertEquals(HERE, devices.serverText)
        assertEquals(emptyList(), store.queueEntries())
    }

    // Asks

    @Test
    fun `asks when the fade is there before the pull`() = runTest {
        edited()
        devices.otherDeviceTrashes()
        assertEquals(1, devices.fullSync().push!!.conflicts)
        assertAsks()
    }

    @Test
    fun `asks when the fade lands after the pull and before the send reads the note`() = runTest {
        edited()
        fadeAt("note")
        assertEquals(1, devices.fullSync().push!!.conflicts)
        assertAsks()
    }

    @Test
    fun `asks when the fade comes live before the send`() = runTest {
        edited()
        devices.otherDeviceTrashes()
        assertEquals(listOf(true), devices.live())
        assertAsks()
        assertEquals(1, devices.fullSync().push!!.conflicts)
        assertAsks()
    }

    // Does not ask

    @Test
    fun `does not ask when the fade lands between the read and the write`() = runTest {
        edited()
        fadeAt("updateNote")
        assertEquals(DrainResult(processed = 1), devices.fullSync().push)
        assertEquals(2, server.names.count { it == "updateNote" })
        assertFadedWithNoQuestion()
    }

    @Test
    fun `does not ask when the fade lands after the write, whether a pull or the stream brings it`() {
        for (comesLive in listOf(false, true)) runTest {
            val test = FadeOrderTest()
            test.edited()
            assertEquals(DrainResult(processed = 1), test.devices.fullSync().push)
            test.server.changes.clear()
            test.devices.otherDeviceTrashes()
            if (comesLive) assertEquals(listOf(true), test.devices.live()) else test.devices.fullSync()
            test.assertFadedWithNoQuestion()
        }
    }

    @Test
    fun `does not ask when the write landed first and its answer was lost`() = runTest {
        edited()
        server.script("updateNote", Trouble.LostAnswer)
        assertEquals(1, devices.fullSync().push!!.failed)
        devices.otherDeviceTrashes()
        assertEquals(DrainResult(processed = 1), devices.fullSync().push)
        devices.fullSync()
        assertFadedWithNoQuestion()
    }

    @Test
    fun `does not ask when the fade is stored before the open editor saves the words`() = runTest {
        devices.synced()
        val onScreen = devices.local.contentHash
        devices.otherDeviceTrashes()
        devices.pull()
        store.saveOver(fakeWrite("t", HERE, at = devices.now()), onScreen)
        assertEquals(DrainResult(processed = 1), devices.fullSync().push)
        assertFadedWithNoQuestion()
    }

    // Live, during the send

    /** Fades the note there as [at] arrives, and hands the change to the engine before that request is answered. */
    private suspend fun TestScope.fadeLiveAt(at: String): Boolean {
        edited()
        server.changes.clear()
        val engine = drainOf(store, ServerSyncTransport(store, server, devices::now), now = devices::now, pullServer = server)
        val sent = CompletableDeferred<Unit>()
        lateinit var taken: Deferred<Boolean>
        server.before = { request ->
            if (request.name == at) {
                server.before = {}
                devices.otherDeviceTrashes()
                val event = server.changes.last()
                taken = async { engine.take(event) }
                sent.await()
            }
        }
        val run = async { engine.drain() }
        runCurrent()
        // It waits for the send.
        assertFalse(taken.isCompleted)
        assertEquals(SyncStatus.PENDING, devices.local.syncStatus)
        sent.complete(Unit)
        run.await()
        return taken.await()
    }

    @Test
    fun `a fade that comes live during the send is decided by the send, before its read`() = runTest {
        assertFalse(fadeLiveAt("note"))
        assertAsks()
    }

    @Test
    fun `a fade that comes live during the send is decided by the send, after its read`() = runTest {
        // Older by now than the row the write got back.
        assertFalse(fadeLiveAt("updateNote"))
        assertFadedWithNoQuestion()
    }

    // Deleted for good after the fade

    @Test
    fun `asks about a delete only when this device has asked about the note, or the delete comes live`() = runTest {
        edited()
        devices.otherDeviceTrashes()
        server.remove(noteOne)
        // Unheard of: the row is made again from here ("Writes": the row is gone).
        assertEquals(DrainResult(processed = 1), devices.fullSync().push)
        assertEquals(emptyList(), store.openConflicts())
        assertEquals(HERE, devices.serverText)
        assertNull(devices.row.value("deleted_at"))

        devices.edit("<p>again</p>")
        server.changes.clear()
        server.remove(noteOne)
        devices.live()
        assertTrue(devices.preview().isDeletedElsewhere)
        assertEquals(ConflictResult.RESOLVED, devices.resolve(ConflictChoice.LOCAL))
    }
}
