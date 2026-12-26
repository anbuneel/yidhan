package com.yidhan.store.sync

import com.yidhan.core.library.ServerNoteRow
import com.yidhan.core.store.noteOne
import com.yidhan.core.store.noteTwo
import com.yidhan.core.sync.PullServer
import com.yidhan.core.sync.SchemaCompatibility
import com.yidhan.core.sync.SchemaGate
import com.yidhan.core.sync.SessionEndedException
import com.yidhan.store.LocalStoreException
import com.yidhan.store.database
import java.time.Instant
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest

/** `fullSync` in `src/services/syncEngine.pull.test.ts` and `SyncPullTests.swift`. Sends alone are in [SyncDrainTest]. */
@OptIn(ExperimentalCoroutinesApi::class)
class SyncEngineTest {
    private val devices = TwoDevices().apply {
        create()
        otherDeviceMakes()
    }
    private val store get() = devices.store
    private val server get() = devices.server
    private val pause = SyncPause()
    private val transport = FakeTransport()
    private val created = store.queueEntries()

    /** Holds the answer to the first read until a test lets it go. */
    private inner class Held : PullServer by server {
        val asked = mutableListOf<Instant?>()
        val gate = CompletableDeferred<Unit>()
        override suspend fun notes(changedAfter: Instant?): List<ServerNoteRow> {
            asked += changedAfter
            gate.await()
            return server.notes(changedAfter)
        }
    }

    private fun TestScope.engine(from: PullServer = server, isOnline: () -> Boolean = { true }) =
        drainOf(store, transport, pause, isOnline, pullServer = from)

    // Where it must not sync

    @Test
    fun `nothing is asked or sent while paused, and resume lets it go`() = runTest {
        pause.pause()
        val run = async { engine().fullSync() }
        runCurrent()
        assertEquals(emptyList(), server.names)
        assertEquals(emptyList(), transport.sent)
        pause.resume()
        val result = run.await()
        assertEquals(1, result.pull?.pulledNotes)
        assertEquals(1, result.push?.processed)
    }

    @Test
    fun `nothing is asked or sent offline`() = runTest {
        assertEquals(FullSyncResult(push = DrainResult()), engine(isOnline = { false }).fullSync())
        assertEquals(emptyList(), server.names)
        assertEquals(emptyList(), transport.sent)
    }

    @Test
    fun `a stop during the pull stores nothing and sends nothing, and the next sync starts afresh`() = runTest {
        val held = Held()
        val engine = engine(held)
        val stopped = async { engine.fullSync() }
        runCurrent()
        engine.stop()
        val next = async { engine.fullSync() }
        assertEquals(FullSyncResult(stopped = true), stopped.await())
        assertNull(store.note(noteTwo))
        assertEquals(created, store.queueEntries())
        runCurrent()
        held.gate.complete(Unit)
        val result = next.await()
        assertEquals(listOf(1, 1), listOf(result.pull?.pulledNotes, result.push?.processed))
        assertEquals(2, held.asked.size)
    }

    @Test
    fun `a stop as the pull ends sends nothing`() = runTest {
        lateinit var engine: SyncEngine
        engine = engine(object : PullServer by server {
            override suspend fun tagLinks() = server.tagLinks().also { engine.stop() }
        })
        assertEquals(FullSyncResult(stopped = true), engine.fullSync())
        assertEquals(emptyList(), transport.sent)
        assertNull(store.note(noteTwo))
    }

    @Test
    fun `a stop ends a sync that waits for a pause`() = runTest {
        pause.pause()
        val engine = engine()
        val run = async { engine.fullSync() }
        runCurrent()
        engine.stop()
        assertEquals(FullSyncResult(stopped = true), run.await())
        assertEquals(emptyList(), server.names)
    }

    @Test
    fun `an ended session in the pull sends nothing`() = runTest {
        val ended = object : PullServer by server {
            override suspend fun notes(changedAfter: Instant?) = throw SessionEndedException()
        }
        assertEquals(FullSyncResult(sessionEnded = true), engine(ended).fullSync())
        assertEquals(emptyList(), transport.sent)
        assertEquals(created, store.queueEntries())
    }

    @Test
    fun `a gate that closes during the pull ends the sync`() = runTest {
        val gate = SchemaGate()
        val closing = object : PullServer by server {
            override suspend fun tagLinks() = server.tagLinks().also { gate.compatibility = SchemaCompatibility.DatabaseBehind(0, 1) }
        }
        val gated = database(devices.driver, gate = gate)
        assertFailsWith<LocalStoreException> { drainOf(gated, transport, pullServer = closing).fullSync() }
        assertNull(store.note(noteTwo))
        assertEquals(emptyList(), transport.sent)
    }

    // The sync

    @Test
    fun `should combine pull and push results`() = runTest {
        val result = devices.fullSync()
        assertEquals(PullResult(pulledNotes = 1), result.pull)
        assertEquals(DrainResult(processed = 1), result.push)
        assertEquals(setOf(noteOne.value, noteTwo.value), server.notes.keys)
        // It pulls first, so its own note is not among what it pulled.
        assertEquals(listOf("notes", "noteIds", "tags", "tagIds", "tagLinks", "note", "insertNote"), server.names)
        assertEquals(PullResult(), devices.fullSync().pull)
    }

    @Test
    fun `holds queue ownership continuously across the full-sync pull and push phases`() = runTest {
        val held = Held()
        val engine = engine(held)
        val full = async { engine.fullSync() }
        runCurrent()
        val alone = async { engine.drain() }
        runCurrent()
        assertEquals(emptyList(), transport.sent)
        held.gate.complete(Unit)
        assertEquals(DrainResult(processed = 1), full.await().push)
        assertEquals(DrainResult(), alone.await())
        assertEquals(1, transport.sent.size)
    }

    @Test
    fun `two callers share one sync, and one that goes away does not end it`() = runTest {
        val held = Held()
        val engine = engine(held)
        val first = launch { engine.fullSync() }
        val second = async { engine.fullSync() }
        runCurrent()
        first.cancelAndJoin()
        held.gate.complete(Unit)
        assertEquals(1, second.await().push?.processed)
        assertEquals(1, held.asked.size)
        assertNotNull(store.note(noteTwo))
        engine.fullSync()
        assertEquals(2, held.asked.size)
    }

    @Test
    fun `what waits is sent also after a pull that failed or was refused`() = runTest {
        server.script("notes", Trouble.Refused(500))
        val failed = engine().fullSync()
        assertEquals(1, failed.pull?.errors?.size)
        assertEquals(1, failed.push?.processed)
        devices.edit()
        devices.otherDeviceMakes(columns = arrayOf("content" to "<p>Plain</p>"))
        val refused = engine().fullSync()
        assertTrue(refused.pull!!.refused)
        assertEquals(1, refused.push?.processed)
    }

    @Test
    fun `a pause during the pull lets the sync finish`() = runTest {
        val held = Held()
        val run = async { engine(held).fullSync() }
        runCurrent()
        pause.pause()
        held.gate.complete(Unit)
        assertEquals(1, run.await().push?.processed)
    }
}
