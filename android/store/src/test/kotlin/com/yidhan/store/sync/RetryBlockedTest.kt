package com.yidhan.store.sync

import com.yidhan.core.store.noteOne
import com.yidhan.core.store.noteTwo
import com.yidhan.core.sync.SchemaCompatibility
import com.yidhan.core.sync.SchemaGate
import com.yidhan.store.LocalStoreException
import com.yidhan.store.QueueStatus
import com.yidhan.store.database
import com.yidhan.store.everything
import com.yidhan.store.moveToTrash
import com.yidhan.store.run
import com.yidhan.store.setPinned
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotNull
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest

/** `SyncEngine.retryBlocked`, where it must not fire first. The app's side of it is `RetryBlockedShouldNotFireTest` there. */
@OptIn(ExperimentalCoroutinesApi::class)
class RetryBlockedTest {
    private val devices = TwoDevices()
    private val store get() = devices.store
    private val server get() = devices.server
    private val statuses get() = store.queueEntries().map { it.status }

    private fun TestScope.engine() = drainOf(store, ServerSyncTransport(store, server, devices::now), now = devices::now, pullServer = server)

    private suspend fun blockedPin() {
        devices.synced()
        store.setPinned(noteOne, true, devices.now())
        server.script("updateNote", Trouble.Refused(403, "42501"))
        assertEquals(1, devices.sync().blocked)
        server.requests.clear()
    }

    @Test
    fun `no run retries by itself`() = runTest {
        blockedPin()
        val engine = engine()
        repeat(3) {
            engine.drain()
            engine.fullSync()
        }
        assertEquals(listOf(QueueStatus.BLOCKED), statuses)
        assertEquals(0, server.names.count { it == "updateNote" })
    }

    @Test
    fun `nothing is reset while a run is on its way, and nothing goes twice`() = runTest {
        blockedPin()
        devices.create(id = noteTwo)
        val answer = CompletableDeferred<Unit>()
        server.before = { if (it.name == "insertNote") answer.await() }
        val engine = engine()
        val run = async { engine.drain() }
        runCurrent()
        val retry = async { engine.retryBlocked() }
        runCurrent()
        assertEquals(1, statuses.count { it == QueueStatus.BLOCKED })
        answer.complete(Unit)
        assertEquals(1, run.await().processed)
        assertEquals(1, retry.await())
        assertEquals(listOf(QueueStatus.PENDING), statuses)
        // A run of its own, not the one that was there before the retry.
        assertEquals(1, engine.drain().processed)
        assertEquals(1, server.names.count { it == "updateNote" })
        assertEquals(1, server.names.count { it == "insertNote" })
    }

    @Test
    fun `a server that refuses for good is asked once for each retry`() = runTest {
        blockedPin()
        val engine = engine()
        for (retries in 1..3) {
            server.script("updateNote", Trouble.Refused(403, "42501"))
            assertEquals(1, engine.retryBlocked())
            repeat(5) { engine.fullSync() }
            assertEquals(retries, server.names.count { it == "updateNote" })
            assertEquals(listOf(QueueStatus.BLOCKED), statuses)
        }
        assertEquals("[42501] fake refusal", store.queueCounts().blockedError)
    }

    @Test
    fun `a closed gate changes nothing`() = runTest {
        blockedPin()
        val gate = SchemaGate().apply { compatibility = SchemaCompatibility.DatabaseBehind(0, 1) }
        val before = devices.driver.everything()
        assertFailsWith<LocalStoreException> { drainOf(database(devices.driver, gate = gate), FakeTransport()).retryBlocked() }
        assertEquals(before, devices.driver.everything())
    }

    /** The answer to the first try was lost, so the server has the words already. */
    @Test
    fun `a retried create and a retried edit whose answers were lost make no second note and no conflict`() = runTest {
        for (isNew in listOf(true, false)) {
            val devices = TwoDevices()
            val request = if (isNew) "insertNote" else "updateNote"
            if (isNew) devices.create() else devices.run { synced(); edit() }
            devices.server.script(request, Trouble.LostAnswer)
            devices.sync()
            devices.driver.run("UPDATE syncQueue SET status = 'blocked', retryCount = 5, blockedAt = 1")
            val engine = drainOf(devices.store, ServerSyncTransport(devices.store, devices.server, devices::now), now = devices::now)
            assertEquals(1, engine.retryBlocked())
            assertEquals(1 to 0, engine.drain().run { processed to conflicts })
            assertEquals(1, devices.server.notes.size)
            assertEquals(devices.localText, devices.serverText)
            assertEquals(QueueCounts(0, 0), devices.store.queueCounts())
        }
    }

    @Test
    fun `words that were blocked while another device wrote become a conflict after the retry, with both kept`() = runTest {
        devices.synced()
        devices.edit()
        server.script("updateNote", Trouble.Refused(403, "42501"))
        devices.sync()
        devices.otherDeviceWrites()
        val engine = engine()
        // Until then the pull leaves the note alone, and nothing asks.
        assertEquals(0, engine.fullSync().push?.conflicts)
        engine.retryBlocked()
        assertEquals(1, engine.fullSync().push?.conflicts)
        assertEquals(listOf(HERE, THERE), listOf(devices.localText, devices.serverText))
        assertNotNull(store.conflict(noteOne))
    }

    @Test
    fun `what is unsent says whether some of it is blocked`() = runTest {
        blockedPin()
        assertEquals(true to setOf(noteOne), store.unsent().run { hasBlocked to notes })
        store.retryBlockedEntries(devices.now())
        assertEquals(false, store.unsent().hasBlocked)
        store.moveToTrash(noteOne, devices.now())
        assertEquals(QueueCounts(2, 0), store.queueCounts())
    }
}
